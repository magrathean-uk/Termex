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
        case snippet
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
        /// The import carries no secret, or carries the private key this device already holds in
        /// other bytes; the record's existing secret reference, and whatever this device holds for
        /// it, is kept.
        case keepExisting
        /// The import carries no password and changes where the record connects (host,
        /// port, username, jump host, or a name this device resolves through ssh_config
        /// to another destination). The record's password binding is cleared so the password
        /// is never offered to the new destination; the user adds it again in the server's settings.
        /// The Keychain item itself is never deleted.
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
            /// Several records on this device share the id; all of them are updated (for keys,
            /// all that hold the incoming key).
            case existing
            /// The import's copies of the id are different keys, or none is the key this device
            /// holds under the id. The copy matching this device's copy is used (else the one
            /// with most secrets, else the first); every other copy is skipped and listed in
            /// `skipped`. When this device holds the id and no copy matches it (even a single
            /// copy), every copy is skipped.
            case differentKey
        }

        var kind: ItemKind
        var id: UUID
        var source: Source
        /// How many copies of the id the import carries.
        var count: Int
        /// For `differentKey`: the incoming copies that were not imported.
        var skipped: [SkippedCopy] = []
    }

    /// An incoming copy left out because it shares an id with a different item.
    struct SkippedCopy: Equatable, Sendable {
        var label: String
        var fingerprint: String?
    }

    /// An incoming item left out because its content is unusable or unsafe to apply.
    struct Rejection: Equatable, Sendable {
        enum Reason: Sendable {
            /// The server's port is outside 1 to 65535. The whole server is left out.
            case serverPort
            /// A port of the forward is outside 1 to 65535. The rest of its server is imported.
            case forwardPort
            /// The private key is not the key this device holds under the id. The whole key is left out.
            case differentPrivateKey
            /// The key lives in the Secure Enclave of another device. The whole key is left out.
            case secureEnclaveKey
        }

        var reason: Reason
        var label: String
    }

    var entries: [Entry] = []
    var duplicates: [Duplicate] = []
    var rejections: [Rejection] = []

    func rejectedLabels(_ reason: Rejection.Reason) -> [String] {
        rejections.filter { $0.reason == reason }.map(\.label)
    }

    var conflicts: [Entry] {
        entries.filter { if case .conflict = $0.action { return true } else { return false } }
    }

    /// Keeps at most one item per id, in first-occurrence order, and records the repeats.
    ///
    /// Without `sameItem`, all copies of an id are one item and are not compared with each other.
    /// Copies of an id that `sameItem` treats as one item collapse to the copy with the
    /// highest `secretCount` (the earliest on a tie), with `merge` folding in what the other
    /// copies of that item add (counted in `count`, not listed as skipped: nothing is lost).
    /// So a copy carrying a secret is never dropped for one that does not, and a copy missing
    /// identifying fields is judged with them. When copies are different items, one is kept: the one
    /// `matchesExisting` accepts (it returns nil when this device holds nothing under the id),
    /// else the one with most secrets, then the earliest. If this device holds the id and no
    /// copy matches, none is kept. Every copy not kept is listed through `describe`, never
    /// dropped silently.
    ///
    /// Identified and unidentified copies never mix (D21): when any copy of an id is
    /// `identified`, the unidentified copies of that id are skipped and listed before any
    /// clustering, so they never join, complete or supply material to an identified copy.
    /// Only when every copy is unidentified do they cluster among themselves.
    mutating func uniqueIncoming<Item>(
        _ items: [Item],
        kind: ItemKind,
        id: (Item) -> UUID,
        secretCount: (Item) -> Int = { _ in 0 },
        sameItem: ((Item, Item) -> Bool)? = nil,
        merge: (Item, Item) -> Item = { kept, _ in kept },
        matchesExisting: (Item) -> Bool? = { _ in nil },
        identified: (Item) -> Bool = { _ in true },
        describe: (Item) -> SkippedCopy = { _ in SkippedCopy(label: "", fingerprint: nil) }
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
            let allCopies = groups[itemID] ?? []
            let hasIdentified = allCopies.contains(where: identified)
            let copies = hasIdentified ? allCopies.filter(identified) : allCopies
            let unidentified = hasIdentified ? allCopies.filter { !identified($0) } : []
            var clusters: [[Item]] = []
            if let sameItem {
                for copy in copies {
                    if let index = clusters.firstIndex(where: { $0.allSatisfy { sameItem($0, copy) } }) {
                        clusters[index].append(copy)
                    } else {
                        clusters.append([copy])
                    }
                }
            } else {
                clusters = [copies]
            }
            let representatives = clusters.compactMap { cluster in
                Self.mostSecrets(cluster, secretCount: secretCount).map { cluster.reduce($0, merge) }
            }
            let matches = representatives.map(matchesExisting)
            let candidates: [Int]
            if matches.contains(true) {
                candidates = matches.indices.filter { matches[$0] == true }
            } else if matches.contains(false) {
                candidates = []
            } else {
                candidates = Array(representatives.indices)
            }
            let preferred = Self.mostSecrets(candidates, secretCount: { secretCount(representatives[$0]) })
            if let preferred {
                unique.append(representatives[preferred])
            }
            let skipped = (clusters.indices.filter { $0 != preferred }.flatMap { clusters[$0] } + unidentified)
                .map(describe)
            if allCopies.count > 1 || !skipped.isEmpty {
                duplicates.append(Duplicate(
                    kind: kind, id: itemID,
                    source: skipped.isEmpty ? .incoming : .differentKey,
                    count: allCopies.count, skipped: skipped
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

    /// "SHA256:" fingerprints with base64 padding stripped, so a legacy unpadded pin and the padded
    /// form KnownHostsStore writes compare equal. Other formats are returned unchanged.
    static func canonicalFingerprint(_ fingerprint: String) -> String {
        guard fingerprint.hasPrefix("SHA256:") else { return fingerprint }
        var body = Substring(fingerprint.dropFirst("SHA256:".count))
        while body.hasSuffix("=") { body = body.dropLast() }
        return "SHA256:" + body
    }

    /// A SHA-256 host key fingerprint in the padded form that KnownHostsStore writes. Anything that
    /// is not the unpadded base64 of 32 bytes is returned unchanged.
    static func paddedFingerprint(_ fingerprint: String) -> String {
        let padded = canonicalFingerprint(fingerprint) + "="
        guard fingerprint.hasPrefix("SHA256:"),
              Data(base64Encoded: String(padded.dropFirst("SHA256:".count)))?.count == 32 else { return fingerprint }
        return padded
    }

    /// The shared trust rule for host keys: the same key is unchanged, a different key
    /// for an endpoint that is already trusted is a conflict, never a silent update.
    static func hostKeyAction(trustedFingerprint: String?, incomingFingerprint: String) -> Action {
        guard let trustedFingerprint else { return .add }
        guard canonicalFingerprint(trustedFingerprint) != canonicalFingerprint(incomingFingerprint) else {
            return .unchanged
        }
        return .conflict(.hostKeyChanged(
            trustedFingerprint: trustedFingerprint,
            incomingFingerprint: incomingFingerprint
        ))
    }
}
