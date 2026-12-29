import Foundation

/// What the transfer engines have to remember across launches but cannot keep
/// in a `TransferRecord` without changing the saved model.
@MainActor
struct TransferMemos {
    private static let overwriteKey = "TermexTransferOverwriteConsents"
    private static let leftoversKey = "TermexTransferRemoteLeftovers"
    private static let demoKey = "TermexDemoTransfers"
    private static let serversKey = "TermexTransferServers"

    let defaults: UserDefaults

    // MARK: Overwrite answers

    func hasOverwriteConsent(for id: UUID) -> Bool {
        overwriteConsents.contains(id.uuidString)
    }

    func rememberOverwriteConsent(for id: UUID) {
        guard !hasOverwriteConsent(for: id) else { return }
        defaults.set(overwriteConsents + [id.uuidString], forKey: Self.overwriteKey)
    }

    func forgetOverwriteConsent(for id: UUID) {
        guard hasOverwriteConsent(for: id) else { return }
        defaults.set(overwriteConsents.filter { $0 != id.uuidString }, forKey: Self.overwriteKey)
    }

    /// Drops what was noted for records that no longer exist.
    func keepNotes(of ids: Set<UUID>) {
        for key in [Self.overwriteKey, Self.demoKey] {
            let noted = defaults.stringArray(forKey: key) ?? []
            let kept = noted.filter { UUID(uuidString: $0).map(ids.contains) == true }
            guard kept.count != noted.count else { continue }
            defaults.set(kept, forKey: key)
        }
        let kept = chosenServers.filter { UUID(uuidString: $0.key).map(ids.contains) == true }
        guard kept.count != chosenServers.count else { return }
        defaults.set(kept, forKey: Self.serversKey)
    }

    private var overwriteConsents: [String] {
        defaults.stringArray(forKey: Self.overwriteKey) ?? []
    }

    // MARK: Transfers for a server that was not in use yet

    /// The server that the user chose a transfer for, when the engine still
    /// had another one.
    func chosenServer(for id: UUID) -> String? {
        chosenServers[id.uuidString]
    }

    /// nil forgets it.
    func rememberChosenServer(_ server: String?, for id: UUID) {
        var all = chosenServers
        guard all[id.uuidString] != server else { return }
        all[id.uuidString] = server
        defaults.set(all, forKey: Self.serversKey)
    }

    private var chosenServers: [String: String] {
        defaults.dictionary(forKey: Self.serversKey) as? [String: String] ?? [:]
    }

    // MARK: Transfers of demo mode

    /// Such a transfer names files that no real server has, so it must never
    /// run, or be shown, outside demo mode.
    var demoTransfers: Set<UUID> {
        Set((defaults.stringArray(forKey: Self.demoKey) ?? []).compactMap { UUID(uuidString: $0) })
    }

    func rememberDemoTransfer(_ id: UUID) {
        let known = defaults.stringArray(forKey: Self.demoKey) ?? []
        guard !known.contains(id.uuidString) else { return }
        defaults.set(known + [id.uuidString], forKey: Self.demoKey)
    }

    func forgetDemoTransfer(_ id: UUID) {
        guard let known = defaults.stringArray(forKey: Self.demoKey), known.contains(id.uuidString) else { return }
        defaults.set(known.filter { $0 != id.uuidString }, forKey: Self.demoKey)
    }

    // MARK: Unfinished uploads that still have to be removed from a server

    func remoteLeftovers(on server: String) -> [String] {
        allRemoteLeftovers[server] ?? []
    }

    func addRemoteLeftover(_ path: String, on server: String) {
        let known = remoteLeftovers(on: server)
        guard !known.contains(path) else { return }
        setRemoteLeftovers(known + [path], on: server)
    }

    func removeRemoteLeftover(_ path: String, on server: String) {
        let known = remoteLeftovers(on: server)
        guard known.contains(path) else { return }
        setRemoteLeftovers(known.filter { $0 != path }, on: server)
    }

    private var allRemoteLeftovers: [String: [String]] {
        defaults.dictionary(forKey: Self.leftoversKey) as? [String: [String]] ?? [:]
    }

    private func setRemoteLeftovers(_ paths: [String], on server: String) {
        var all = allRemoteLeftovers
        all[server] = paths.isEmpty ? nil : paths
        defaults.set(all, forKey: Self.leftoversKey)
    }
}
