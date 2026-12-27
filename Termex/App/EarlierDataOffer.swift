import SwiftData
import SwiftUI

/// Asks whether records that only an earlier version's file still holds should come back.
@MainActor
struct EarlierDataOffer: ViewModifier {
    let container: ModelContainer

    @State private var found: EarlierStoreTakeover.Summary?
    @State private var mayStillSync = false
    @State private var showsFailure = false

    /// One window asks for the whole app.
    private static var hasLooked = false
    private static var looks = 0
    /// True while a window still looks, so that other notices wait for this one.
    static var isLooking: Bool { looks > 0 }

    func body(content: Content) -> some View {
        content
            .task { await look() }
            .alert(
                StartupRecoveryContent.earlierDataTitle,
                isPresented: Binding(
                    get: { found != nil },
                    set: { if !$0 { found = nil } }
                ),
                presenting: found
            ) { _ in
                Button(StartupRecoveryContent.bringBackTitle) { bringBack() }
                Button(StartupRecoveryContent.leaveOutTitle) {
                    TermexModelContainerFactory.earlierStore.leaveOut()
                }
                Button(StartupRecoveryContent.askLaterTitle, role: .cancel) {}
            } message: { summary in
                Text(StartupRecoveryContent.earlierDataMessage(summary, mayStillSync: mayStillSync))
            }
            .alert(StartupRecoveryContent.bringBackFailureTitle, isPresented: $showsFailure) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(StartupRecoveryContent.bringBackFailureMessage)
            }
    }

    private func look() async {
        guard !UITestBootstrap.isEnabled, !AppModeManager.isDemoModeEnabled() else { return }
        Self.looks += 1
        defer { Self.looks -= 1 }
        let appLock = AppLockCoordinator.shared
        let syncs = TermexModelContainerFactory.launchSyncMode == .appleCloud
        var waitedForSync = 0
        // Records that iCloud is about to deliver are not missing. Without an account no
        // import ever ends, so the wait has a limit.
        while (appLock.isEnabled && appLock.isLocked)
            || (syncs && !CloudKitImportMonitor.shared.state.isSettled && waitedForSync < 60) {
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            waitedForSync += 1
        }
        guard !Self.hasLooked else { return }
        Self.hasLooked = true
        mayStillSync = syncs && !CloudKitImportMonitor.shared.state.isSettled
        found = TermexModelContainerFactory.earlierStore.offer(in: container)
    }

    private func bringBack() {
        do {
            try TermexModelContainerFactory.earlierStore.bringBack(into: container)
        } catch {
            showsFailure = true
        }
    }
}
