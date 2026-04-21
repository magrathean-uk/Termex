import Foundation
import Network

/// Triggers the iOS local network permission dialog only when a likely LAN target
/// is about to be used for SSH.
enum LocalNetworkPermissionTrigger {
    @MainActor private static var browser: NWBrowser?
    @MainActor private static var hasRequestedPermission = false

    @MainActor
    static func requestAtLaunchIfNeeded() async {
        guard !UITestBootstrap.shouldSkipLocalNetworkPrompt else { return }
        guard !hasRequestedPermission else { return }

        hasRequestedPermission = true
        await startPrompt()
    }

    @MainActor
    static func requestIfNeeded(for hosts: [String]) async {
        guard !UITestBootstrap.shouldSkipLocalNetworkPrompt else { return }
        guard !hasRequestedPermission else { return }
        guard hosts.contains(where: requiresLocalNetworkPermission(for:)) else { return }

        hasRequestedPermission = true
        await startPrompt()
    }

    @MainActor
    private static func startPrompt() async {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_ssh._tcp", domain: "local."), using: params)
        browser.stateUpdateHandler = { _ in }
        browser.browseResultsChangedHandler = { _, _ in }
        browser.start(queue: .main)
        Self.browser = browser

        try? await Task.sleep(for: .seconds(1.2))
        browser.cancel()
        if Self.browser === browser { Self.browser = nil }
    }

    private static func requiresLocalNetworkPermission(for rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return false }

        if host == "localhost" || host == "::1" || host.hasSuffix(".local") {
            return true
        }

        if isPrivateIPv4(host) || isLocalIPv6(host) {
            return true
        }

        return false
    }

    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }

        switch (octets[0], octets[1]) {
        case (10, _):
            return true
        case (127, _):
            return true
        case (169, 254):
            return true
        case (172, 16...31):
            return true
        case (192, 168):
            return true
        default:
            return false
        }
    }

    private static func isLocalIPv6(_ host: String) -> Bool {
        let normalized = host.lowercased()
        return normalized == "::1"
            || normalized.hasPrefix("fe80:")
            || normalized.hasPrefix("fc")
            || normalized.hasPrefix("fd")
    }
}
