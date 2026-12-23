import Foundation

/// Wording and ordering for the screen shown when the data store cannot be
/// opened. Kept free of UI so the order of advice can be tested: preservation
/// first, then Retry, then support, and reinstalling only as a last resort.
enum StartupRecoveryContent {
    static let title = "Termex Couldn't Open Your Data"

    static let preservationNote =
        "Your servers and keys are still on this device. Nothing has been deleted."

    static let retryTitle = "Try Again"

    static let supportTitle = "Share Diagnostics"

    static let supportGuidance =
        "If trying again doesn't help, share diagnostics with support. They contain logs, which can include server names and addresses, but not your passwords or keys."

    static let lastResortNote =
        "Last resort: deleting and reinstalling Termex removes all servers and settings that are not synced. Saved passwords and private keys can stay in the iPhone or iPad Keychain; after reinstalling, delete them under Keys > Unused Secrets. Contact support before doing this."

    /// Reading order of the guidance, top to bottom.
    static let guidance: [String] = [preservationNote, supportGuidance, lastResortNote]

    static func detail(syncModeName: String, errorDescription: String) -> String {
        "Failed to initialise the database (\(syncModeName)): \(errorDescription)"
    }

    // MARK: - Data of an earlier version

    static let earlierDataTitle = "Data from an Earlier Version"
    static let bringBackTitle = "Bring Back"
    static let leaveOutTitle = "Leave Out"
    static let askLaterTitle = "Ask Later"
    static let bringBackFailureTitle = "Couldn't Bring Back Your Data"
    static let bringBackFailureMessage =
        "The old copy is still on this device. Restart Termex to try again."

    static func earlierDataMessage(_ summary: EarlierStoreTakeover.Summary, mayStillSync: Bool) -> String {
        func part(_ count: Int, _ one: String, _ many: String) -> String? {
            count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
        }
        let parts = [
            part(summary.servers, "server", "servers"),
            part(summary.keys, "key", "keys"),
            part(summary.certificates, "certificate", "certificates"),
            part(summary.workplaces, "workspace", "workspaces"),
            part(summary.snippets, "snippet", "snippets"),
            part(summary.trustedHosts, "trusted host", "trusted hosts"),
        ].compactMap { $0 }
        let list = parts.count > 1
            ? parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
            : parts.joined()
        var sentences = [
            "This device still holds \(list) from an earlier version of Termex.",
            "Records that you have deleted since then can be among them, and passwords or keys that are gone have to be added again.",
        ]
        if mayStillSync {
            sentences.append("iCloud sync hasn't finished. If it normally brings your servers, choose \(askLaterTitle).")
        }
        sentences.append("If you leave them out, Termex won't ask again.")
        return sentences.joined(separator: " ")
    }
}
