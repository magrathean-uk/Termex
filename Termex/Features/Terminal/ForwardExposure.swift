import Foundation
import SSHCore
import SwiftUI

/// Remembers which forwards the user allowed other devices to use. It stays on this device, because the
/// answer is about the networks that this device joins.
enum ForwardExposureApproval {
    private static let storageKey = "forwardsOpenToOtherDevices"

    static func isApproved(_ forward: SSHForward, serverID: UUID, defaults: UserDefaults = .standard) -> Bool {
        guard forward.acceptsOtherDevices else { return true }
        return (defaults.stringArray(forKey: storageKey) ?? []).contains(key(for: forward, serverID: serverID))
    }

    static func approve(_ forward: SSHForward, serverID: UUID, defaults: UserDefaults = .standard) {
        guard !isApproved(forward, serverID: serverID, defaults: defaults) else { return }
        let approved = defaults.stringArray(forKey: storageKey) ?? []
        defaults.set(approved + [key(for: forward, serverID: serverID)], forKey: storageKey)
    }

    /// Leaves out the bind port: another port gives other devices the same access.
    private static func key(for forward: SSHForward, serverID: UUID) -> String {
        let target = forward.kind == .dynamic ? "*" : "\(forward.targetHost ?? ""):\(forward.targetPort ?? 0)"
        return "\(serverID.uuidString) \(forward.kind.rawValue) \(forward.bindAddress) \(target)"
    }

    static func question(for forward: SSHForward) -> String {
        let access = forward.kind == .dynamic
            ? "use this proxy, without a password, to reach everything that the server can reach"
            : "use this forward to reach \(forward.targetHost ?? "the target"):\(forward.targetPort ?? 0) through the server"
        return "It listens on \(forward.bindAddress), so any device on the same network can \(access) for as long as the session lasts. To keep it on this device, use the bind address 127.0.0.1."
    }
}

/// Warns below a bind address field when the listener would accept other devices.
struct ForwardExposureWarning: View {
    let bindAddress: String
    /// True for a remote forward, whose bind address is on the server.
    let listensOnServer: Bool

    private var isShown: Bool {
        !listensOnServer
            && !bindAddress.trimmingCharacters(in: .whitespaces).isEmpty
            && !ForwardBindAddress.isLoopback(bindAddress)
    }

    var body: some View {
        if isShown {
            Label(
                "Other devices on your network can use this forward. Enter 127.0.0.1 to keep it on this device.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(TermexDesign.Typography.helper)
            .foregroundStyle(.orange)
            .accessibilityIdentifier("forwards.exposureWarning")
        }
    }
}
