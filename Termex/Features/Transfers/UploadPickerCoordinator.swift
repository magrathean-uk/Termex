import Foundation
import Observation
import SwiftUI

/// Where a batch will land, as known when the batch was prepared.
enum UploadDestination: Equatable {
    /// A folder the shell reported after the last reconnect and the last Return.
    case folder(String)
    /// No folder has ever been reported (no shell integration), so the home folder is the deliberate target.
    case homeFallback
    /// A folder was reported once but has been overtaken by a reconnect or a command.
    /// The user must pick or confirm the folder; it is never replaced by home silently.
    /// `otherHost` is set when the report named another machine than the login shell did (empty: no name).
    case needsConfirmation(lastKnown: String?, otherHost: String? = nil)

    /// Classifies an OSC 7 report. `reportCount` is the number of reports seen so far and
    /// `staleThroughCount` the count at the last reconnect or Return; a report only counts
    /// as current when it arrived after that point.
    static func resolve(
        reportedPath: String?,
        reportCount: Int,
        staleThroughCount: Int,
        otherHost: String? = nil
    ) -> UploadDestination {
        guard reportCount > 0 else { return .homeFallback }
        let path = reportedPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !path.isEmpty else { return .needsConfirmation(lastKnown: nil) }
        if let otherHost { return .needsConfirmation(lastKnown: path, otherHost: otherHost) }
        guard reportCount > staleThroughCount else { return .needsConfirmation(lastKnown: path) }
        return .folder(path)
    }

    /// The destination for a persistent tmux session. Only tmux knows the folder there: what was reported came
    /// from the login shell. Without an answer from tmux the user is asked.
    func insideTmux(paneFolder: String?) -> UploadDestination {
        if let paneFolder { return .folder(paneFolder) }
        switch self {
        case .folder(let path): return .needsConfirmation(lastKnown: path)
        case .homeFallback: return .needsConfirmation(lastKnown: nil)
        case .needsConfirmation: return self
        }
    }
}

/// The immutable scope that is confirmed and enqueued: nothing is resolved again afterwards.
struct UploadPlan: Equatable {
    struct Item: Equatable {
        let url: URL
        let bytes: Int64
    }

    let serverID: String
    let serverName: String
    let folder: String
    let isHomeFallback: Bool
    let items: [Item]

    var count: Int { items.count }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    var urls: [URL] { items.map(\.url) }
}

/// A batch waiting for the user. Shown by `PreTransferWarningSheet`.
struct UploadPrompt: Identifiable, Equatable {
    let id = UUID()
    let serverID: String
    let serverName: String
    let items: [UploadPlan.Item]
    let destination: UploadDestination
    let showsLargeTransferWarning: Bool

    var count: Int { items.count }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    var needsFolderChoice: Bool {
        if case .needsConfirmation = destination { return true }
        return false
    }

    /// Text a folder field starts with when the folder needs confirming.
    var suggestedFolder: String {
        // A folder on another machine is no suggestion for this one.
        if case .needsConfirmation(let lastKnown?, nil) = destination { return lastKnown }
        return "~"
    }
}

@MainActor
protocol UploadEnqueuing: AnyObject {
    var serverID: String { get }
    var serverName: String { get }
    func enqueueConfirmedUpload(localFiles: [URL], to remoteDir: String)
}

extension TransferEngine: UploadEnqueuing {
    func enqueueConfirmedUpload(localFiles: [URL], to remoteDir: String) {
        enqueueUpload(localFiles: localFiles, to: remoteDir)
    }
}

/// The one warning and continuation for every upload route (terminal picker and file browser).
@MainActor
@Observable
final class UploadPickerCoordinator {
    enum Submission: Equatable {
        case enqueued(UploadPlan)
        case awaitingConfirmation
        case rejected
    }

    static let hideLargeTransferWarningKey = "TermexHideLargeTransferWarning"
    static let largeTransferThreshold: Int64 = 50 * 1024 * 1024

    private(set) var prompt: UploadPrompt?

    /// A swipe dismissal drops the pending engine as well as the visible prompt.
    var promptBinding: Binding<UploadPrompt?> {
        Binding(get: { self.prompt }, set: { if $0 == nil { self.cancel() } })
    }

    @ObservationIgnored private var pendingEngine: (any UploadEnqueuing)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sizeOf: (URL) -> Int64

    init(defaults: UserDefaults = .standard, sizeOf: @escaping (URL) -> Int64 = UploadPickerCoordinator.fileSize) {
        self.defaults = defaults
        self.sizeOf = sizeOf
    }

    nonisolated static func fileSize(of url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        return Int64(values?.fileSize ?? values?.totalFileAllocatedSize ?? 0)
    }

    /// A terminal's reported folder always needs confirmation, even without a size warning.
    @discardableResult
    func submitFromTerminal(
        urls: [URL],
        engine: any UploadEnqueuing,
        serverName: String? = nil,
        destination: UploadDestination
    ) -> Submission {
        submit(urls: urls, engine: engine, serverName: serverName, destination: destination, alwaysConfirm: true)
    }

    /// Captures server, destination and the full selection now. Enqueues at once when nothing needs
    /// confirming; otherwise holds the batch in `prompt`. A second batch is refused while one is waiting.
    /// `alwaysConfirm` is for a destination that came from terminal output, which any printed text can forge.
    @discardableResult
    func submit(
        urls: [URL],
        engine: any UploadEnqueuing,
        serverName: String? = nil,
        destination: UploadDestination,
        alwaysConfirm: Bool = false
    ) -> Submission {
        guard !urls.isEmpty, prompt == nil else { return .rejected }
        let items = urls.map { UploadPlan.Item(url: $0, bytes: sizeOf($0)) }
        let name = Self.displayName(serverName, fallback: engine.serverName)
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        let large = total >= Self.largeTransferThreshold
            || items.contains { $0.bytes >= Self.largeTransferThreshold }
        let warn = large && !defaults.bool(forKey: Self.hideLargeTransferWarningKey)
        let needsFolder: Bool
        if case .needsConfirmation = destination { needsFolder = true } else { needsFolder = false }

        if !warn && !needsFolder && !alwaysConfirm {
            let plan = Self.plan(engine: engine, name: name, items: items, destination: destination, chosen: nil)!
            engine.enqueueConfirmedUpload(localFiles: plan.urls, to: plan.folder)
            return .enqueued(plan)
        }
        pendingEngine = engine
        prompt = UploadPrompt(
            serverID: engine.serverID,
            serverName: name,
            items: items,
            destination: destination,
            showsLargeTransferWarning: warn
        )
        return .awaitingConfirmation
    }

    /// Enqueues the batch exactly as prompted. `folder` is required (and validated) only when the
    /// prompt asked the user to choose one. Returns nil, keeping the prompt open, if it is invalid.
    @discardableResult
    func confirm(dontShowAgain: Bool, folder: String? = nil) -> UploadPlan? {
        guard let prompt, let engine = pendingEngine else { return nil }
        var chosen: String?
        if prompt.needsFolderChoice {
            guard let valid = Self.validatedFolder(folder ?? "") else { return nil }
            chosen = valid
        }
        guard let plan = Self.plan(
            engine: engine, name: prompt.serverName, items: prompt.items,
            destination: prompt.destination, chosen: chosen
        ) else { return nil }
        if dontShowAgain && prompt.showsLargeTransferWarning {
            defaults.set(true, forKey: Self.hideLargeTransferWarningKey)
        }
        self.prompt = nil
        pendingEngine = nil
        engine.enqueueConfirmedUpload(localFiles: plan.urls, to: plan.folder)
        return plan
    }

    /// Drops the batch; nothing is enqueued.
    func cancel() {
        prompt = nil
        pendingEngine = nil
    }

    /// Remote folders must be absolute or home-relative; anything else is ambiguous.
    nonisolated static func validatedFolder(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "~" || trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") else { return nil }
        return trimmed
    }

    private static func displayName(_ name: String?, fallback: String) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func plan(
        engine: any UploadEnqueuing,
        name: String,
        items: [UploadPlan.Item],
        destination: UploadDestination,
        chosen: String?
    ) -> UploadPlan? {
        let folder: String
        var home = false
        switch destination {
        case .folder(let path): folder = path
        case .homeFallback: folder = "~"; home = true
        case .needsConfirmation:
            guard let chosen else { return nil }
            folder = chosen
        }
        return UploadPlan(
            serverID: engine.serverID, serverName: name, folder: folder, isHomeFallback: home, items: items
        )
    }
}
