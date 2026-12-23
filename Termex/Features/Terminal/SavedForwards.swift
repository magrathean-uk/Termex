import Foundation
import SSHCore
import SwiftData

/// Keeps a running forward with its server, so that the next connection starts it again.
@MainActor
enum SavedForwards {
    static func contains(_ forward: SSHForward, in server: ServerProfile) -> Bool {
        let wanted = config(for: forward)
        return server.portForwards.contains { saved in
            saved.type == wanted.type
                && saved.bindAddress == wanted.bindAddress
                && saved.bindPort == wanted.bindPort
                // A dynamic forward has no target; whatever a form left there does not count.
                && (wanted.type == .dynamic
                    || (saved.targetAddress == wanted.targetAddress && saved.targetPort == wanted.targetPort))
        }
    }

    /// Only a running forward of a saved server can be kept. One that comes from the server's own list or
    /// from its SSH config starts by itself already.
    static func canSave(_ session: ForwardSession, to server: ServerProfile) -> Bool {
        session.status == .active
            && session.source != .config
            && (1...65_535).contains(session.forward.bindPort)
            && server.modelContext != nil
            && !contains(session.forward, in: server)
    }

    static func save(
        _ forward: SSHForward,
        to server: ServerProfile,
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        guard let context = server.modelContext, !contains(forward, in: server) else { return }
        let previous = server.portForwardsData
        server.portForwards += [config(for: forward)]
        do {
            try commit(context)
        } catch {
            // The list must not show a forward that was not saved.
            server.portForwardsData = previous
            throw error
        }
    }

    private static func config(for forward: SSHForward) -> PortForwardConfig {
        let type: PortForwardType
        switch forward.kind {
        case .local: type = .local
        case .remote: type = .remote
        case .dynamic: type = .dynamic
        }
        var config = PortForwardConfig(type: type, bindAddress: forward.bindAddress, bindPort: forward.bindPort)
        if type != .dynamic {
            config.targetAddress = forward.targetHost ?? ""
            config.targetPort = forward.targetPort ?? 0
        }
        return config
    }
}
