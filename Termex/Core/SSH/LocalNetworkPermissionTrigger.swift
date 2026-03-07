import Foundation
import Network

/// Triggers the iOS local network permission dialog as early as possible (at app launch).
/// Without this, the first SSH connection to a LAN host fails while the permission
/// dialog is shown, requiring the user to retry manually.
enum LocalNetworkPermissionTrigger {
    @MainActor private static var browser: NWBrowser?

    /// Call once at app launch. Harmless if permission was already granted.
    @MainActor
    static func requestIfNeeded() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_ssh._tcp", domain: "local."), using: params)
        browser.stateUpdateHandler = { _ in }
        browser.browseResultsChangedHandler = { _, _ in }
        browser.start(queue: .main)
        Self.browser = browser
        // Stop scanning after 2 s — we only needed it to trigger the prompt
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            browser.cancel()
            Self.browser = nil
        }
    }
}
