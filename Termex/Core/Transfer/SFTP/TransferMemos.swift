import Foundation

/// What the transfer engines have to remember across launches but cannot keep
/// in a `TransferRecord` without changing the saved model.
@MainActor
struct TransferMemos {
    private static let overwriteKey = "TermexTransferOverwriteConsents"
    private static let leftoversKey = "TermexTransferRemoteLeftovers"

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

    /// Drops the answers of records that no longer exist.
    func keepOverwriteConsents(of ids: Set<UUID>) {
        let kept = overwriteConsents.filter { UUID(uuidString: $0).map(ids.contains) == true }
        guard kept.count != overwriteConsents.count else { return }
        defaults.set(kept, forKey: Self.overwriteKey)
    }

    private var overwriteConsents: [String] {
        defaults.stringArray(forKey: Self.overwriteKey) ?? []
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
