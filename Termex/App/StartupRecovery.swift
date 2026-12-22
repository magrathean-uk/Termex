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
        "Last resort: deleting and reinstalling Termex removes all local data, including servers and keys that are not synced. Contact support before doing this."

    /// Reading order of the guidance, top to bottom.
    static let guidance: [String] = [preservationNote, supportGuidance, lastResortNote]

    static func detail(syncModeName: String, errorDescription: String) -> String {
        "Failed to initialise the database (\(syncModeName)): \(errorDescription)"
    }
}
