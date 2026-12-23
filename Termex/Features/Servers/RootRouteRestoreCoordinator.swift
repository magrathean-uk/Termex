import Foundation

/// Pure route-restore policy for RootView. It keeps persistence precedence testable
/// without requiring SwiftUI navigation state or SwiftData fetches.
enum RootRouteRestoreCoordinator {
    static func shouldRestoreResumeTarget(_ target: ResumeTarget?, over route: PersistedRootRoute) -> Bool {
        guard let target else { return false }
        if route.kind == .none { return true }
        guard target.lastUpdatedAt > route.updatedAt else { return false }
        return !routeMatchesResumeTarget(route, target: target)
    }

    static func routeMatchesResumeTarget(_ route: PersistedRootRoute, target: ResumeTarget) -> Bool {
        switch route.kind {
        case .server:
            // The terminal the user was in stays in front of its resumable siblings.
            guard let serverID = route.id ?? route.serverIDs.first else { return false }
            return target.serverIDs.contains(serverID)
        case .workspace:
            return Set(route.serverIDs) == Set(target.serverIDs)
        case .workplace:
            // A resumed session that belongs to the saved workplace must not displace it.
            guard !route.serverIDs.isEmpty, !target.serverIDs.isEmpty else { return false }
            return Set(target.serverIDs).isSubset(of: Set(route.serverIDs))
        case .none:
            return false
        }
    }

    /// The server in use comes first, because a small screen shows only the first panes.
    static func workspaceServerIDs(for target: ResumeTarget) -> [UUID] {
        guard let primaryID = target.primaryServerID, target.serverIDs.contains(primaryID) else {
            return target.serverIDs
        }
        return [primaryID] + target.serverIDs.filter { $0 != primaryID }
    }

    static func shouldDelayInitialRouteRestore(
        hasServers: Bool,
        resumeTarget: ResumeTarget?,
        route: PersistedRootRoute
    ) -> Bool {
        guard !hasServers else { return false }
        return resumeTarget != nil || route.kind != .none
    }
}
