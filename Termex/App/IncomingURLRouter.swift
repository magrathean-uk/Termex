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

    var pendingSSHInput: String?

    private init() {}

    func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "ssh" else { return }
        guard QuickConnectParser.parse(url.absoluteString) != nil else { return }
        pendingSSHInput = url.absoluteString
    }

    func consumePendingSSHInput() -> String? {
        defer { pendingSSHInput = nil }
        return pendingSSHInput
    }
}
