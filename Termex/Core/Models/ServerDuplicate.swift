import Foundation
import SwiftData

/// Copies a saved server with all of its settings.
@MainActor
enum ServerDuplicate {
    enum DuplicateError: LocalizedError {
        case unreadablePassword

        var errorDescription: String? {
            "The saved password cannot be read right now. Nothing was copied. Unlock the device, then try again."
        }
    }

    /// Saves the copy and returns it. The password goes into a Keychain item of its own, so that
    /// deleting either server leaves the other one's password alone.
    static func save(
        of server: ServerProfile,
        among servers: [ServerProfile],
        context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> ServerProfile {
        let passwordID = try copyPassword(server.passwordKeychainID, secureStore: secureStore)
        // The initialiser names every stored field but the pin, which belongs to the original.
        let copy = ServerProfile(
            name: copyName(for: server.displayName, taken: servers.map(\.displayName)),
            hostname: server.hostname,
            port: server.port,
            username: server.username,
            passwordKeychainID: passwordID,
            authModeRaw: server.authModeRaw,
            preferredKeyIDsData: server.preferredKeyIDsData,
            preferredCertificateIDsData: server.preferredCertificateIDsData,
            identitiesOnly: server.identitiesOnly,
            portForwardsData: server.portForwardsData,
            jumpHostID: server.jumpHostID,
            usePersistentTmux: server.usePersistentTmux,
            tmuxWorkingDirectory: server.tmuxWorkingDirectory,
            startupCommand: server.startupCommand,
            startupSnippetIDsData: server.startupSnippetIDsData,
            startupSnippetCommandsData: server.startupSnippetCommandsData,
            environmentVariablesData: server.environmentVariablesData,
            connectionTransportRaw: server.connectionTransportRaw,
            terminalTypeOverride: server.terminalTypeOverride,
            textEncodingRaw: server.textEncodingRaw,
            mouseReportingOverride: server.mouseReportingOverride,
            optionAsMetaOverride: server.optionAsMetaOverride,
            deleteSendsBackspaceOverride: server.deleteSendsBackspaceOverride,
            forceLineModeOverride: server.forceLineModeOverride,
            allowClipboardWritingOverride: server.allowClipboardWritingOverride,
            closeOnDisconnectOverride: server.closeOnDisconnectOverride,
            keepAliveIntervalOverride: server.keepAliveIntervalOverride,
            sshfpCheckOverride: server.sshfpCheckOverride,
            agentForwardingOverride: server.agentForwardingOverride
        )
        // The active context may contain unrelated edits that this operation must leave pending.
        let copyContext = ModelContext(context.container)
        copyContext.autosaveEnabled = false
        do {
            try ServerProfileWriter.insertImported([copy], context: copyContext, commit: commit)
        } catch {
            if let passwordID { secureStore.delete(passwordID) }
            throw error
        }
        return copy
    }

    /// "Web" becomes "Web Copy", then "Web Copy 2" while the first one is taken.
    static func copyName(for name: String, taken: [String]) -> String {
        let taken = Set(taken.map { $0.lowercased() })
        let base = "\(name) Copy"
        var candidate = base
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(number)"
            number += 1
        }
        return candidate
    }

    /// The identifier of the copied password, or nil when this device holds none to copy.
    private static func copyPassword(_ id: String?, secureStore: SecureStoreAdapter) throws -> String? {
        guard let id else { return nil }
        guard let password = secureStore.read(id) else {
            // Only a password that is really absent may be left out without a word.
            guard secureStore.presenceStatus(id) == .missing else { throw DuplicateError.unreadablePassword }
            return nil
        }
        let newID = UUID().uuidString
        try secureStore.save(newID, password)
        return newID
    }
}
