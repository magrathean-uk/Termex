import Foundation

/// What an import would change, computed before anything is written.
///
/// The plan is a plain value and knows nothing about the source format, so archive,
/// known_hosts and ssh_config imports can share it (and a preview can show it).
/// Applying a plan performs only its `add` and `update` entries; `unchanged` and
/// `conflict` entries are never written.
struct ImportPlan: Equatable, Sendable {
    enum ItemKind: String, Sendable {
        case server
        case key
        case certificate
        case knownHost
        case workplace
    }

    enum Action: Equatable, Sendable {
        case add
        case update
        case unchanged
        case conflict(Conflict)
    }

    enum Conflict: Equatable, Sendable {
        /// The incoming host key differs from the key already trusted for this endpoint.
        case hostKeyChanged(trustedFingerprint: String, incomingFingerprint: String)
        /// The incoming host key reuses the id of a key trusted for another endpoint.
        case hostKeyIDInUse(trustedEndpoint: KnownHostEndpointKey)
    }

    enum SecretKind: String, Sendable {
        case password
        case privateKey
        case passphrase
    }

    enum SecretAction: Equatable, Sendable {
        /// The import carries this secret; it is written to secure storage.
        case store
        /// The import carries no secret; the record's existing secret reference, and
        /// whatever this device holds for it, is kept.
        case keepExisting
        /// The import carries no password and changes where the record connects (name,
        /// host, port or username). The device's password is detached so it is never
        /// offered to the new destination; the user is asked for it on next connect.
        /// With several stored copies of the id, only copies whose target changes lose
        /// their password.
        case unbind
    }

    struct SecretChange: Equatable, Sendable {
        var kind: SecretKind
        var action: SecretAction
    }

    struct Entry: Equatable, Sendable {
        var kind: ItemKind
        /// Id of the incoming item.
        var id: UUID
        var label: String
        var action: Action
        var secrets: [SecretChange] = []
    }

    struct Duplicate: Equatable, Sendable {
        enum Source: Sendable {
            /// The import itself repeats the id; the copy carrying the most secrets is
            /// used, the first such copy on a tie.
            case incoming
            /// Several records on this device share the id; all of them are updated.
            case existing
            /// The import repeats the id for keys with different key material; the preferred
            /// copy keeps the id and every other copy is restored under a new id.
            case distinctIncoming
        }

        var kind: ItemKind
        var id: UUID
        var source: Source
        var count: Int
    }

    var entries: [Entry] = []
    var duplicates: [Duplicate] = []

    var conflicts: [Entry] {
        entries.filter { if case .conflict = $0.action { return true } else { return false } }
    }

    /// Keeps one item per id, in first-occurrence order, and records the others as duplicates.
    mutating func uniqueIncoming<Item>(
        _ items: [Item],
        kind: ItemKind,
        id: (Item) -> UUID,
        secretCount: (Item) -> Int = { _ in 0 }
    ) -> [Item] {
        let result = Self.preferredUnique(items, id: id, secretCount: secretCount)
        recordDuplicates(result.items.map(id), counts: result.counts, kind: kind, source: .incoming)
        return result.items
    }

    /// One item per id, in first-occurrence order. Among copies of an id the one with the
    /// highest `secretCount` wins, the earliest on a tie, so a copy that carries a secret is
    /// never dropped for one that does not. Order-independent apart from that tie-break.
    static func preferredUnique<Item>(
        _ items: [Item],
        id: (Item) -> UUID,
        secretCount: (Item) -> Int
    ) -> (items: [Item], counts: [UUID: Int]) {
        var order: [UUID] = []
        var chosen: [UUID: (item: Item, secrets: Int)] = [:]
        var counts: [UUID: Int] = [:]
        for item in items {
            let itemID = id(item)
            let secrets = secretCount(item)
            counts[itemID, default: 0] += 1
            if let current = chosen[itemID] {
                if secrets > current.secrets {
                    chosen[itemID] = (item, secrets)
                }
            } else {
                order.append(itemID)
                chosen[itemID] = (item, secrets)
            }
        }
        return (order.compactMap { chosen[$0]?.item }, counts)
    }

    /// Groups existing records by id without trapping on duplicates, which synced
    /// stores can hold because CloudKit forbids unique constraints.
    mutating func groupExisting<Record>(_ records: [Record], kind: ItemKind, id: (Record) -> UUID) -> [UUID: [Record]] {
        let grouped = Dictionary(grouping: records, by: id)
        var seen = Set<UUID>()
        let ids = records.map(id).filter { seen.insert($0).inserted }
        recordDuplicates(ids, counts: grouped.mapValues(\.count), kind: kind, source: .existing)
        return grouped
    }

    /// The shared trust rule for host keys: the same key is unchanged, a different key
    /// for an endpoint that is already trusted is a conflict, never a silent update.
    static func hostKeyAction(trustedFingerprint: String?, incomingFingerprint: String) -> Action {
        guard let trustedFingerprint else { return .add }
        guard trustedFingerprint != incomingFingerprint else { return .unchanged }
        return .conflict(.hostKeyChanged(
            trustedFingerprint: trustedFingerprint,
            incomingFingerprint: incomingFingerprint
        ))
    }

    private mutating func recordDuplicates(_ orderedIDs: [UUID], counts: [UUID: Int], kind: ItemKind, source: Duplicate.Source) {
        for itemID in orderedIDs {
            if let count = counts[itemID], count > 1 {
                duplicates.append(Duplicate(kind: kind, id: itemID, source: source, count: count))
            }
        }
    }
}
