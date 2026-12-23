import Foundation

/// Pure policy for the ordered members of a named workplace. Kept free of SwiftUI and
/// SwiftData so ordering, de-duplication and focus rules can be tested directly.
enum WorkplaceMembers {
    /// The ordered member ids to show. The saved route order wins; members the
    /// workplace gained since are appended in the workplace's own order. Members the
    /// workplace no longer lists are dropped, because the user removed them on purpose,
    /// unless they are temporary members of this window. A pane closed here stays closed.
    /// Duplicate ids collapse to their first position.
    static func merged(
        savedRouteIDs: [UUID],
        workplaceIDs: [UUID],
        temporaryIDs: [UUID] = [],
        closedIDs: [UUID] = []
    ) -> [UUID] {
        let current = Set(workplaceIDs).union(temporaryIDs)
        var seen = Set<UUID>()
        var result: [UUID] = []
        for id in savedRouteIDs where current.contains(id) && seen.insert(id).inserted {
            result.append(id)
        }
        for id in workplaceIDs where !closedIDs.contains(id) && seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    /// Ordered selection used by the workplace editor: existing members keep their
    /// order, newly ticked servers are appended, unticked ones are dropped.
    static func ordered(existing: [UUID], selected: Set<UUID>, additions: [UUID] = []) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for id in existing + additions where selected.contains(id) && seen.insert(id).inserted {
            result.append(id)
        }
        // Anything selected but not mentioned (defensive): append deterministically.
        for id in selected.sorted(by: { $0.uuidString < $1.uuidString }) where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    /// Keeps the saved focus only while that pane is still a member.
    static func retainedFocus(_ focused: UUID?, members: [UUID]) -> UUID? {
        guard let focused, members.contains(focused) else { return nil }
        return focused
    }

    /// Drops a single member without touching the others' order.
    static func removing(_ id: UUID, from members: [UUID]) -> [UUID] {
        members.filter { $0 != id }
    }
}
