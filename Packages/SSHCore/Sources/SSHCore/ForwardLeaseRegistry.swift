import Foundation

struct ForwardLeaseRegistry<Owner: Hashable & Sendable> {
    struct Entry: Equatable, Sendable {
        let owner: Owner
        let connectionID: UUID
    }

    private var entries: [SSHForwardHandle: Entry] = [:]

    mutating func bind(_ handle: SSHForwardHandle, owner: Owner, connectionID: UUID) {
        entries[handle] = Entry(owner: owner, connectionID: connectionID)
    }

    mutating func remove(_ handle: SSHForwardHandle) -> Entry? {
        entries.removeValue(forKey: handle)
    }

    func entry(for handle: SSHForwardHandle) -> Entry? {
        entries[handle]
    }

    mutating func removeAll(where shouldRemove: (Entry) -> Bool) {
        entries = entries.filter { !shouldRemove($0.value) }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
