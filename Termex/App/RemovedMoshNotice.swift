import ConfigKit
import SwiftUI
import UIKit

/// Tells the person once that the servers which used Mosh now connect over SSH.
struct RemovedMoshNotice {
    static let title = "Mosh is no longer available"
    static let dismissedKey = "removedMoshNoticeDismissed"

    var defaults: DefaultsAdapter = .live

    static func serverCount(storedTransports: [String?]) -> Int {
        storedTransports.filter { $0 == ConnectionTransport.removedMoshRawValue }.count
    }

    /// The value of the server wins over the imported config, as it does for a connection.
    static func forwardsAgent(
        _ servers: [ServerSnapshot],
        config: (ServerSnapshot) -> Bool? = { (try? resolveConfig(for: $0))?.forwardAgent }
    ) -> Bool {
        servers.contains { $0.agentForwardingOverride ?? config($0) ?? false }
    }

    /// nil when there is nothing to tell, or it was told on this device before.
    /// `forwardsAgent`: agent forwarding is on for one of these servers. With Mosh, only the command that
    /// started it had the agent; an SSH session keeps it until the end.
    func message(serverCount: Int, forwardsAgent: Bool = false) -> String? {
        guard serverCount > 0, !defaults.bool(Self.dismissedKey) else { return nil }
        let subject = serverCount == 1
            ? "1 server that used Mosh now connects over SSH. Its other settings are the same."
            : "\(serverCount) servers that used Mosh now connect over SSH. Their other settings are the same."
        let agent = forwardsAgent ? " Agent forwarding, where it is on, now lasts for the whole session." : ""
        return "\(subject)\(agent) Sessions in tmux go on when the connection drops."
    }

    func noteDismissed() {
        defaults.setBool(true, Self.dismissedKey)
    }
}

/// Lets one window at a time show the notice. A window that iOS closes gives its turn back by itself.
@MainActor
final class RemovedMoshNoticeTurn {
    private static weak var holder: RemovedMoshNoticeTurn?

    func take() -> Bool {
        guard Self.holder == nil || Self.holder === self else { return false }
        Self.holder = self
        return true
    }

    func giveBack() {
        if Self.holder === self { Self.holder = nil }
    }
}

/// Shows the notice on the main screen once nothing else is in front of it. Every window looks only
/// while it is in front itself, so a window that nobody sees never holds the notice.
@MainActor
struct RemovedMoshNoticeAlert: ViewModifier {
    let serverCount: Int
    let isOnMainScreen: Bool
    /// Asked only when the notice is about to appear, because it reads the imported config.
    let forwardsAgent: () -> Bool

    private let notice = RemovedMoshNotice()
    @State private var message: String?
    @State private var turn = RemovedMoshNoticeTurn()
    @Environment(\.scenePhase) private var scenePhase

    private struct Occasion: Equatable {
        var serverCount: Int
        var isInFront: Bool
    }

    func body(content: Content) -> some View {
        content
            // Also runs when iCloud or a restored backup brings the first such server.
            .task(id: Occasion(serverCount: serverCount, isInFront: scenePhase == .active && isOnMainScreen)) {
                await show()
            }
            .alert(
                RemovedMoshNotice.title,
                isPresented: Binding(
                    get: { message != nil },
                    set: { if !$0 { close() } }
                ),
                presenting: message
            ) { _ in
                Button("OK") {
                    notice.noteDismissed()
                }
            } message: { text in
                Text(text)
            }
    }

    private func show() async {
        guard !UITestBootstrap.isEnabled, scenePhase == .active, isOnMainScreen, message == nil else { return }
        var clearChecks = 0
        while notice.message(serverCount: serverCount) != nil {
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            // Two in a row, so that an alert which is about to appear goes first.
            clearChecks = canShow ? clearChecks + 1 : 0
            guard clearChecks >= 2, turn.take() else { continue }
            message = notice.message(serverCount: serverCount, forwardsAgent: forwardsAgent())
            return
        }
    }

    private func close() {
        message = nil
        turn.giveBack()
    }

    private var canShow: Bool {
        let appLock = AppLockCoordinator.shared
        guard !(appLock.isEnabled && appLock.isLocked),
              !AppModeManager.isDemoModeEnabled(),
              !EarlierDataOffer.isLooking
        else {
            return false
        }
        // Another alert, a sheet or a full screen cover.
        return !UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
    }
}
