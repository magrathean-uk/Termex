import Foundation

/// Pure route-restore policy for RootView. It keeps persistence precedence testable
/// without requiring SwiftUI navigation state or SwiftData fetches.
enum RootRouteRestoreCoordinator {
    /// A window comes back to the screen it saved. The resume record is one list for the whole app, so it
    /// decides only for a window that saved nothing, or whose old route does not name its servers.
    static func shouldRestoreResumeTarget(_ target: ResumeTarget?, over route: PersistedRootRoute) -> Bool {
        guard let target else { return false }
        if route.kind == .none { return true }
        guard route.serverIDs.isEmpty, route.closedServerIDs.isEmpty else { return false }
        return target.lastUpdatedAt > route.updatedAt
    }

    /// What is left of the resume record without the sessions that other windows come back with and those
    /// that are open already.
    static func uncovered(
        _ target: ResumeTarget?,
        by otherRoutes: [PersistedRootRoute],
        openServerIDs: Set<UUID>
    ) -> ResumeTarget? {
        guard let target else { return nil }
        let covered = openServerIDs.union(otherRoutes.flatMap(\.serverIDs))
        return target.retainingOnlyServers(in: Set(target.serverIDs).subtracting(covered))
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
