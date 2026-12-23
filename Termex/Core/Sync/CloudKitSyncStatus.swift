import CloudKit
import CoreData
import Foundation
import Observation

/// Why iCloud sync does not work, as far as the user can do something about it.
enum CloudKitSyncFailure: Equatable, Sendable {
    case signedOut
    case storageFull
    case restricted
    case refused
    case unreachable
    case other

    /// One failed event can hold many errors, so the reason that explains most comes first.
    init(_ codes: [CloudKitErrorCode]) {
        let cloudKit = Set(codes.filter { $0.domain == CKErrorDomain }.compactMap { CKError.Code(rawValue: $0.code) })
        // Core Data's own code for "no iCloud account".
        let hasNoAccount = codes.contains(CloudKitErrorCode(domain: NSCocoaErrorDomain, code: 134_400))
        if hasNoAccount || !cloudKit.isDisjoint(with: [.notAuthenticated, .accountTemporarilyUnavailable]) {
            self = .signedOut
        } else if cloudKit.contains(.quotaExceeded) {
            self = .storageFull
        } else if !cloudKit.isDisjoint(with: [.managedAccountRestricted, .permissionFailure]) {
            self = .restricted
        } else if !cloudKit.isDisjoint(with: [.invalidArguments, .serverRejectedRequest, .badContainer, .missingEntitlement]) {
            self = .refused
        } else if !cloudKit.isDisjoint(with: [
            .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy, .serverResponseLost,
        ]) {
            self = .unreachable
        } else {
            self = .other
        }
    }

    var message: String {
        switch self {
        case .signedOut:
            return "Nothing syncs now. Check in the Settings app of your device that you are signed in to iCloud."
        case .storageFull:
            return "The last sync failed, because your iCloud storage is full."
        case .restricted:
            return "The last sync failed, because this iCloud account may not store app data."
        case .refused:
            return "iCloud refused the last sync. Share App Diagnostics with the developer, because this needs a fix in Termex."
        case .unreachable:
            return "The last sync did not reach iCloud. It is tried again by itself."
        case .other:
            return "The last sync failed. It is tried again by itself. If this stays, share App Diagnostics with the developer."
        }
    }
}

struct CloudKitErrorCode: Hashable, Sendable {
    var domain: String
    var code: Int

    /// The codes of an error and of the errors inside it. Nothing else is kept, because the texts
    /// and the user info can name records.
    static func all(in error: any Error, depth: Int = 0) -> Set<CloudKitErrorCode> {
        let error = error as NSError
        var codes: Set<CloudKitErrorCode> = [CloudKitErrorCode(domain: error.domain, code: error.code)]
        guard depth < 3 else { return codes }
        let perRecord = error.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: any Error] ?? [:]
        for inner in error.underlyingErrors + Array(perRecord.values) {
            codes.formUnion(all(in: inner, depth: depth + 1))
        }
        return codes
    }
}

/// How iCloud sync went, for the line under its switch in Settings and for the diagnostics log.
/// Apart from `CloudKitImportState`, which only successful imports may settle.
@MainActor @Observable
final class CloudKitSyncStatus {
    enum Kind: String, CaseIterable, Sendable {
        case setup
        case importing = "import"
        case exporting = "export"
    }

    /// A setup, import or export that has ended.
    struct EndedEvent: Equatable, Sendable {
        var kind: Kind
        var endDate: Date
        /// Nil after a success, and empty when the system gave no reason for the failure.
        var errorCodes: [CloudKitErrorCode]?

        init(kind: Kind, endDate: Date, errorCodes: [CloudKitErrorCode]?) {
            self.kind = kind
            self.endDate = endDate
            self.errorCodes = errorCodes
        }

        /// Nil while the event still runs.
        init?(_ event: NSPersistentCloudKitContainer.Event) {
            guard let endDate = event.endDate else { return nil }
            switch event.type {
            case .setup: kind = .setup
            case .import: kind = .importing
            case .export: kind = .exporting
            @unknown default: return nil
            }
            self.endDate = endDate
            guard !event.succeeded else { return }
            let codes: Set<CloudKitErrorCode> = event.error.map { CloudKitErrorCode.all(in: $0) } ?? []
            // In a fixed order, so that a repeated failure is recognised.
            errorCodes = codes.sorted { ($0.domain, $0.code) < ($1.domain, $1.code) }
        }
    }

    static let shared = CloudKitSyncStatus()
    static let lastSuccessKey = "iCloudSync.lastSuccess"

    /// The end of the last import or export that worked, also in an earlier launch.
    private(set) var lastSuccess: Date?
    private var latest: [Kind: EndedEvent] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lastSuccess = defaults.object(forKey: Self.lastSuccessKey) as? Date
    }

    /// Nil when the latest event of every kind worked.
    var failure: CloudKitSyncFailure? {
        for kind in Kind.allCases {
            if let codes = latest[kind]?.errorCodes { return CloudKitSyncFailure(codes) }
        }
        return nil
    }

    func record(_ event: EndedEvent) {
        let previous = latest[event.kind]
        latest[event.kind] = event
        // Events are frequent, so only a change goes into the log.
        let isChange = previous.map { $0.errorCodes != event.errorCodes } ?? true
        if let codes = event.errorCodes {
            guard isChange else { return }
            let reason = codes.map { "\($0.domain) \($0.code)" }.joined(separator: ", ")
            Log.diagnosticsError(
                "iCloud sync \(event.kind.rawValue) failed at \(event.endDate.formatted(.iso8601)): \(reason.isEmpty ? "no reason given" : reason)"
            )
            return
        }
        if isChange {
            Log.diagnosticsInfo("iCloud sync \(event.kind.rawValue) succeeded at \(event.endDate.formatted(.iso8601))")
        }
        guard event.kind != .setup else { return }
        // Records only move once the setup is complete, so an earlier failure of it is over.
        if latest[.setup]?.errorCodes != nil { latest[.setup] = nil }
        lastSuccess = event.endDate
        defaults.set(event.endDate, forKey: Self.lastSuccessKey)
    }

    /// Asks whether the iCloud account can sync at all. Nil when it can, or when that is not known.
    static func accountProblem() async -> CloudKitSyncFailure? {
        guard let status = try? await CKContainer.default().accountStatus() else { return nil }
        switch status {
        case .noAccount, .temporarilyUnavailable: return .signedOut
        case .restricted: return .restricted
        case .available, .couldNotDetermine: return nil
        @unknown default: return nil
        }
    }
}

/// The line under the iCloud switch.
struct SyncStatusLine: Equatable {
    let text: String
    let isProblem: Bool

    /// `selected` is the choice in Settings, `launched` the mode this launch opened the store with.
    /// Nil when sync is off and stays off.
    init?(
        selected: SyncMode,
        launched: SyncMode,
        isDemoMode: Bool,
        accountProblem: CloudKitSyncFailure?,
        failure: CloudKitSyncFailure?,
        lastSuccess: Date?
    ) {
        var problem: CloudKitSyncFailure?
        if isDemoMode {
            guard selected == .appleCloud else { return nil }
            text = "Nothing syncs in Demo Mode. Sync starts again when you have left it and restarted Termex."
        } else if selected != .appleCloud {
            guard launched == .appleCloud else { return nil }
            text = "Sync stops the next time Termex launches."
        } else if let accountProblem {
            problem = accountProblem
            text = accountProblem.message
        } else if launched != .appleCloud {
            text = "Sync starts the next time Termex launches. Close it completely and open it again."
        } else if let failure {
            problem = failure
            text = failure.message
        } else if let lastSuccess {
            text = "Last synced \(lastSuccess.formatted(date: .abbreviated, time: .shortened))."
        } else {
            text = "Nothing has synced yet."
        }
        isProblem = problem != nil
    }
}
