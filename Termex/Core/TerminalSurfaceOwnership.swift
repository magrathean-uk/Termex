import Foundation

/// Which scene (window) currently presents each server's terminal surface.
///
/// A terminal controller owns exactly one surface view, so two windows cannot
/// both show the same server. This registry makes that explicit: a scene must
/// hold the claim before it renders the surface, and a claim only changes hands
/// through `move`, which the user asks for. It holds no sessions and no I/O.
struct TerminalSurfaceOwnership: Equatable {
    enum Claim: Equatable {
        case granted
        case ownedElsewhere(sceneID: String)
    }

    private(set) var owners: [UUID: String] = [:]
    /// Scenes currently in the foreground-active phase.
    private(set) var activeScenes: Set<String> = []

    func owner(of serverID: UUID) -> String? {
        owners[serverID]
    }

    func servers(ownedBy sceneID: String) -> Set<UUID> {
        Set(owners.filter { $0.value == sceneID }.map(\.key))
    }

    /// Takes the surface if it is free or already ours. Never takes it from another scene.
    mutating func claim(_ serverID: UUID, for sceneID: String) -> Claim {
        guard let current = owners[serverID], current != sceneID else {
            owners[serverID] = sceneID
            return .granted
        }
        return .ownedElsewhere(sceneID: current)
    }

    /// The explicit "Move Here" action. Returns the scene that lost the surface, if any.
    @discardableResult
    mutating func move(_ serverID: UUID, to sceneID: String) -> String? {
        let previous = owners[serverID]
        owners[serverID] = sceneID
        return previous == sceneID ? nil : previous
    }

    /// Releases the claim only if this scene still holds it, so a late
    /// disappearance in the old window cannot drop the new owner's claim.
    mutating func release(_ serverID: UUID, from sceneID: String) {
        guard owners[serverID] == sceneID else { return }
        owners.removeValue(forKey: serverID)
    }

    /// A scene was closed: frees every surface it held.
    @discardableResult
    mutating func releaseAll(from sceneID: String) -> Set<UUID> {
        let released = servers(ownedBy: sceneID)
        for id in released { owners.removeValue(forKey: id) }
        activeScenes.remove(sceneID)
        return released
    }

    /// The session itself ended: nobody presents it any more.
    mutating func forget(_ serverID: UUID) {
        owners.removeValue(forKey: serverID)
    }

    mutating func forgetAll() {
        owners.removeAll()
    }

    mutating func sceneBecameActive(_ sceneID: String) {
        activeScenes.insert(sceneID)
    }

    /// Returns the servers that should be suspended for this scene going to the
    /// background: its own surfaces, plus unpresented sessions only when no other
    /// scene is still active.
    mutating func sceneEnteredBackground(_ sceneID: String, allServers: Set<UUID>) -> Set<UUID> {
        activeScenes.remove(sceneID)
        var affected = servers(ownedBy: sceneID)
        if activeScenes.isEmpty {
            affected.formUnion(allServers.filter { owners[$0] == nil })
        }
        return affected
    }

    /// Servers to resume when this scene becomes active: its own, plus any that nobody presents.
    func serversToResume(forActive sceneID: String, allServers: Set<UUID>) -> Set<UUID> {
        servers(ownedBy: sceneID).union(allServers.filter { owners[$0] == nil })
    }
}

/// Whether a server may get a connectable session right now.
enum SessionAdmission: Equatable {
    /// A session for this server already exists.
    case existing
    case available
    case atCapacity

    static func evaluate(existingServerIDs: Set<UUID>, serverID: UUID, limit: Int) -> SessionAdmission {
        if existingServerIDs.contains(serverID) { return .existing }
        return existingServerIDs.count < limit ? .available : .atCapacity
    }
}
