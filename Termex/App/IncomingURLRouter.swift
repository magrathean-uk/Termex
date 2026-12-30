import Foundation
import Observation

/// Relays `ssh://` URLs from the scene's `onOpenURL` to the server list,
/// which presents the Quick Connect confirmation pre-filled. Connections are
/// never started directly from a URL — the user always confirms first, and
/// known-host prompts apply unchanged.
@MainActor
@Observable
final class IncomingURLRouter {
    static let shared = IncomingURLRouter()

    private(set) var pendingSSHInput: String?
    /// The window that received the link, or nil while no server list has claimed it.
    @ObservationIgnored private var receivingSceneID: String?

    /// The app uses `shared`; tests make their own.
    init() {}

    /// The app and the server list of the same window both report a link, in either order. Only the
    /// server list knows its window, so a report without one keeps what the other said.
    func handle(_ url: URL, sceneID: String? = nil) {
        guard url.scheme?.lowercased() == "ssh" else { return }
        let input = url.absoluteString
        if sceneID != nil || pendingSSHInput != input { receivingSceneID = sceneID }
        // Validation happens in the confirmation flow, so an invalid port is
        // explained to the user instead of being dropped silently.
        pendingSSHInput = input
    }

    /// Hands the link over once, and only to the window that received it. A link without a known
    /// window goes to the first one that asks.
    func consumePendingSSHInput(sceneID: String? = nil) -> String? {
        guard let input = pendingSSHInput else { return nil }
        if let sceneID, let receivingSceneID, receivingSceneID != sceneID { return nil }
        pendingSSHInput = nil
        receivingSceneID = nil
        return input
    }
}
