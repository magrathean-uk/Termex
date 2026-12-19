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
            guard target.serverIDs.count == 1 else { return false }
            let expectedID = target.primaryServerID ?? target.serverIDs.first
            return (route.id ?? route.serverIDs.first) == expectedID
        case .workspace:
            return route.serverIDs == target.serverIDs
        case .workplace:
            // A resumed session that belongs to the saved workplace must not displace it.
            guard !route.serverIDs.isEmpty, !target.serverIDs.isEmpty else { return false }
            return Set(target.serverIDs).isSubset(of: Set(route.serverIDs))
        case .none:
            return false
        }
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
