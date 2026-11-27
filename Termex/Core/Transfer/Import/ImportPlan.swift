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
        /// The import carries no password and changes where the record connects (host,
        /// port, username, jump host, or a name this device resolves through ssh_config
        /// to another destination). The device's password is detached so it is never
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
        /// For `distinctIncoming`: the new ids the other distinct copies were restored under.
        var reassignedIDs: [UUID] = []
    }

    var entries: [Entry] = []
    var duplicates: [Duplicate] = []

    var conflicts: [Entry] {
        entries.filter { if case .conflict = $0.action { return true } else { return false } }
    }

    /// Keeps one item per id, in first-occurrence order, and records the repeats as duplicates.
    ///
    /// Copies of an id that `sameItem` treats as one item collapse to the copy with the
    /// highest `secretCount` (the earliest on a tie), so a copy carrying a secret is never
    /// dropped for one that does not. Copies that are different items are all kept: the
    /// preferred one keeps the id (the one `matchesExisting` says this device already holds
    /// under that id, else the one with most secrets, then the earliest) and every other one
    /// is returned through `reassign`, which gives it a new id, right after it.
    mutating func uniqueIncoming<Item>(
        _ items: [Item],
        kind: ItemKind,
        id: (Item) -> UUID,
        secretCount: (Item) -> Int = { _ in 0 },
        sameItem: (Item, Item) -> Bool = { _, _ in true },
        matchesExisting: (Item) -> Bool = { _ in false },
        reassign: (Item) -> Item = { $0 }
    ) -> [Item] {
        var order: [UUID] = []
        var groups: [UUID: [Item]] = [:]
        for item in items {
            let itemID = id(item)
            if groups[itemID] == nil {
                order.append(itemID)
            }
            groups[itemID, default: []].append(item)
        }

        var unique: [Item] = []
        for itemID in order {
            let copies = groups[itemID] ?? []
            var clusters: [[Item]] = []
            for copy in copies {
                if let index = clusters.firstIndex(where: { $0.allSatisfy { sameItem($0, copy) } }) {
                    clusters[index].append(copy)
                } else {
                    clusters.append([copy])
                }
            }
            let representatives = clusters.compactMap { Self.mostSecrets($0, secretCount: secretCount) }
            guard let preferred = clusters.firstIndex(where: { $0.contains(where: matchesExisting) })
                ?? Self.mostSecrets(Array(representatives.indices), secretCount: { secretCount(representatives[$0]) }) else {
                continue
            }
            unique.append(representatives[preferred])
            var reassigned: [UUID] = []
            for (index, representative) in representatives.enumerated() where index != preferred {
                let moved = reassign(representative)
                reassigned.append(id(moved))
                unique.append(moved)
            }
            if copies.count > 1 {
                duplicates.append(Duplicate(
                    kind: kind, id: itemID,
                    source: reassigned.isEmpty ? .incoming : .distinctIncoming,
                    count: copies.count, reassignedIDs: reassigned
                ))
            }
        }
        return unique
    }

    /// The element with the highest `secretCount`, the earliest on a tie.
    private static func mostSecrets<Element>(_ elements: [Element], secretCount: (Element) -> Int) -> Element? {
        var best: (element: Element, secrets: Int)?
        for element in elements {
            let secrets = secretCount(element)
            if let current = best, secrets <= current.secrets {
                continue
            }
            best = (element, secrets)
        }
        return best?.element
    }

    /// Groups existing records by id without trapping on duplicates, which synced
    /// stores can hold because CloudKit forbids unique constraints.
    mutating func groupExisting<Record>(_ records: [Record], kind: ItemKind, id: (Record) -> UUID) -> [UUID: [Record]] {
        let grouped = Dictionary(grouping: records, by: id)
        var seen = Set<UUID>()
        let ids = records.map(id).filter { seen.insert($0).inserted }
        for recordID in ids {
            if let count = grouped[recordID]?.count, count > 1 {
                duplicates.append(Duplicate(kind: kind, id: recordID, source: .existing, count: count))
            }
        }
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
}
