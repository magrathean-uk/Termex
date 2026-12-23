@preconcurrency import NIOSSH
import SSHCore
import XCTest
@testable import Termex

final class RecoveryPresentationTests: XCTestCase {
    func testStartupGuidanceLeadsWithPreservationAndMentionsReinstallLastWithWarning() {
        let guidance = StartupRecoveryContent.guidance
        XCTAssertEqual(guidance.first, StartupRecoveryContent.preservationNote)
        XCTAssertTrue(guidance[0].contains("still on this device"))
        XCTAssertFalse(guidance[0].lowercased().contains("reinstall"))
        XCTAssertFalse(guidance[1].lowercased().contains("reinstall"))
        let last = guidance.last ?? ""
        XCTAssertTrue(last.lowercased().contains("reinstall"))
        XCTAssertTrue(last.contains("removes all servers and settings that are not synced"))
        XCTAssertEqual(StartupRecoveryContent.retryTitle, "Try Again")
    }

    func testShellIntegrationRemovalFailureNamesRemovalAndDestination() {
        let message = ShellIntegrationOperation.remove.failureMessage(
            destination: "ada@example.test", rcPath: "~/.zshrc", reason: "Permission denied."
        )
        XCTAssertEqual(ShellIntegrationOperation.remove.failureTitle, "Removal Failed")
        XCTAssertTrue(message.contains("remove"))
        XCTAssertFalse(message.lowercased().contains("install"))
        XCTAssertTrue(message.contains("ada@example.test"))
        XCTAssertEqual(ShellIntegrationOperation.install.failureTitle, "Install Failed")
    }

    func testShellIntegrationSuccessNamesOperationAndDestination() {
        let removed = ShellIntegrationOperation.remove.successMessage(
            destination: "ada@example.test", rcPath: "~/.zshrc", output: "\n"
        )
        XCTAssertEqual(removed, "Removed from ~/.zshrc on ada@example.test.")
        let installed = ShellIntegrationOperation.install.successMessage(
            destination: "ada@example.test", rcPath: "~/.zshrc", output: "Done"
        )
        XCTAssertEqual(installed, "Installed in ~/.zshrc on ada@example.test. Done")
    }

    func testRemoteDestinationLabel() {
        XCTAssertEqual(RemoteDestinationLabel.text(username: "ada", hostname: "h.test", port: 22), "ada@h.test")
        XCTAssertEqual(RemoteDestinationLabel.text(username: "ada", hostname: "h.test", port: 2222), "ada@h.test:2222")
        XCTAssertEqual(RemoteDestinationLabel.text(username: "", hostname: "h.test", port: 22), "h.test")
    }

    func testCapabilityLabelsDistinguishUnavailableFromNeedsConfiguration() {
        XCTAssertEqual(AdvancedCapabilityStatus.Availability.blocked.label, "Unavailable on this device")
        XCTAssertEqual(AdvancedCapabilityStatus.Availability.needsConfiguration.label, "Needs configuration")
        let tailnet = AdvancedCapabilityCatalog.statuses().first { $0.capability == .tailnetImport }
        XCTAssertEqual(tailnet?.availability, .needsConfiguration)
    }

    func testDemoModeErrorNoLongerMentionsSubscribing() {
        let diagnostic = SSHDiagnostic.from(SSHCoreError.connectionsDisabled)
        XCTAssertEqual(diagnostic.suggestion, "Leave Demo Mode in Settings to connect.")
        XCTAssertFalse(diagnostic.summary.contains("Subscribe"))
    }

    /// Removing the stored key turns the warning about a changed key into an ordinary first contact.
    func testOnlyAChangedKeyEverOffersToReplaceTheTrustedOne() {
        let sshErrors: [NIOSSHError.ErrorType] = [
            .invalidExchangeHashSignature, .invalidHostKeyForKeyExchange, .keyExchangeNegotiationFailure,
            .unknownPublicKey, .invalidCertificate, .protocolViolation, .weakSharedSecret, .tcpShutdown,
        ]
        let diagnostics = sshErrors.map { SSHDiagnostic.fromNIOSSH($0, raw: "raw") } + [
            SSHDiagnostic.from(SSHFPError.mismatch(hostname: "h.example")),
            SSHDiagnostic.from(KnownHostsError.trustDenied(hostname: "h.example", port: 22)),
            SSHDiagnostic.from(SSHCoreError.timeout),
            SSHDiagnostic.from(SSHCoreError.connectionLost),
        ]
        for diagnostic in diagnostics {
            let advice = "\(diagnostic.detail) \(diagnostic.suggestion)".lowercased()
            for word in ["remove", "removing", "delete", "replace"] {
                XCTAssertFalse(advice.contains(word), "\(diagnostic.title): \(advice)")
            }
            XCTAssertNil(diagnostic.autoFix, diagnostic.title)
        }
        for type in [NIOSSHError.ErrorType.invalidExchangeHashSignature, .invalidHostKeyForKeyExchange] {
            let diagnostic = SSHDiagnostic.fromNIOSSH(type, raw: "raw")
            XCTAssertTrue(diagnostic.detail.contains("intercepting"), diagnostic.title)
            XCTAssertTrue(diagnostic.suggestion.contains("Keep any stored key"), diagnostic.title)
        }

        let changed = SSHDiagnostic.from(
            KnownHostsError.keyMismatch(hostname: "h.example", port: 22, expected: "SHA256:old", received: "SHA256:new")
        )
        XCTAssertEqual(changed.autoFix, .updateHostKey(hostname: "h.example", port: 22))
        XCTAssertEqual(changed.kind, .hostKeyChanged)
    }

    /// A password typed after a failure at a jump host must not look like one for the server.
    func testFailureAtAJumpHostNamesItAndShowsItsBanner() {
        let jumpHost = SSHJumpHost(hostname: "jump.example.com", port: 2222, username: "ada", index: 0)
        let refused = SSHDiagnostic.from(
            SSHConnectionFailure(reason: .authenticationFailed, jumpHost: jumpHost, banner: "Authorised users only")
        )
        XCTAssertTrue(refused.summary.contains("jump.example.com"))
        XCTAssertTrue(refused.suggestion.contains("ada@jump.example.com:2222"))
        XCTAssertTrue(refused.detail.contains("Authorised users only"))
        XCTAssertEqual(refused.autoFix, .retryWithPassword(password: ""))
        XCTAssertEqual(refused.kind, .authentication)

        let lost = SSHDiagnostic.from(SSHConnectionFailure(reason: .timeout, jumpHost: jumpHost, banner: nil))
        XCTAssertNil(lost.autoFix)
        XCTAssertEqual(lost.kind, .timeout)

        let missing = SSHDiagnostic.from(
            JumpHostCredentialsError(
                name: "Bastion",
                host: SSHHost(hostname: "jump.example.com", port: 22, username: "ada"),
                reason: .missingPassword
            )
        )
        XCTAssertTrue(missing.summary.contains("Bastion"))
        XCTAssertEqual(missing.autoFix, .retryWithPassword(password: ""))
    }

    func testChangedKeyBehindAJumpHostCanStillBeAccepted() {
        let error = KnownHostsJumpRouteError(
            mismatch: .keyMismatch(hostname: "10.0.0.5", port: 22, expected: "SHA256:old", received: "SHA256:new"),
            jumpHosts: ["jump.example.com"]
        )
        let diagnostic = SSHDiagnostic.from(error)
        XCTAssertEqual(diagnostic.autoFix, .updateHostKey(hostname: "10.0.0.5", port: 22))
        XCTAssertTrue(diagnostic.detail.contains("jump.example.com"))
    }

    func testRefusedRequestDoesNotLookLikeAFailedLogin() {
        for refusal in [SSHRequestRefusedError.command, .shell] {
            let diagnostic = SSHDiagnostic.from(refusal)
            XCTAssertEqual(diagnostic.title, "Request Refused")
            XCTAssertNil(diagnostic.autoFix)
        }
    }

    @MainActor
    func testKeysThatWereLeftOutAreNamedOnlyForARefusedLogin() {
        let skipped = ["Key Deploy could not be read: its data is missing from the keychain."]
        let refused = SSHErrorView(
            diagnostic: .from(SSHCoreError.authenticationFailed), skippedKeys: skipped, onDismiss: {}
        )
        XCTAssertTrue(refused.copyPayload.contains("Key Deploy could not be read"))
        let lost = SSHErrorView(diagnostic: .from(SSHCoreError.connectionLost), skippedKeys: skipped, onDismiss: {})
        XCTAssertFalse(lost.copyPayload.contains("Key Deploy"))
    }

    func testSettingsNotesStateWhenChangesApplyAndWhatResetNames() {
        XCTAssertTrue(SettingsEffectNotes.connections.contains("new connections"))
        XCTAssertTrue(SettingsEffectNotes.wipeScope.contains("known hosts"))
        XCTAssertTrue(SettingsEffectNotes.resetKeeps.contains("servers"))
    }

    private func makeServer(
        _ name: String,
        authMode: AuthMode = .key,
        keyIDs: [String],
        certificateIDs: [UUID] = []
    ) -> ServerProfile {
        let server = ServerProfile(name: name, hostname: "h.test", username: "ada", authModeRaw: authMode.rawValue)
        server.preferredKeyIDs = keyIDs
        server.preferredCertificateIDs = certificateIDs
        return server
    }

    func testKeyDeletionNamesTheServersAndWhatIsLost() {
        let key = KeyRecord(name: "Deploy", keyType: "ssh-ed25519", keychainID: "key-id")
        let servers = [
            makeServer("Prod", keyIDs: ["key-id"]),
            makeServer("Password", authMode: .password, keyIDs: ["key-id"]),
            makeServer("Other", keyIDs: ["other-id"]),
        ]
        let names = KeyIdentityPresentation.serverNames(using: key, in: servers)
        XCTAssertEqual(names, ["Prod"])

        func message(
            keepsCopy: Bool = false,
            location: KeyIdentityPresentation.KeyLocation = .stored,
            syncMode: SyncMode = .localOnly
        ) -> String {
            KeyIdentityPresentation.keyDeletionMessage(
                servers: names, keepsCopy: keepsCopy, location: location, syncMode: syncMode
            )
        }
        XCTAssertTrue(message().contains("Prod"))
        XCTAssertTrue(message().contains("cannot be undone"))
        XCTAssertFalse(message().contains("iCloud"))
        XCTAssertTrue(message(syncMode: .appleCloud).contains("every other device"))
        XCTAssertTrue(message(location: .secureEnclave).contains("never be restored"))
        XCTAssertTrue(message(location: .missingOnThisDevice, syncMode: .appleCloud).contains("Another device may still hold it"))
        XCTAssertTrue(message(keepsCopy: true).contains("private key is kept"))
    }

    func testCertificateDeletionCountsServersThatUseItThroughItsKey() {
        let certificate = CertificateRecord(name: "Cert", certType: "user", publicKeyData: Data([1]))
        let key = KeyRecord(name: "Deploy", keyType: "ssh-ed25519", keychainID: "key-id")
        key.certificateIDs = [certificate.id]
        let servers = [
            makeServer("Selected", keyIDs: ["key-id"], certificateIDs: [certificate.id]),
            makeServer("Through key", keyIDs: ["key-id"]),
            makeServer("Other certificate", keyIDs: ["key-id"], certificateIDs: [UUID()]),
        ]
        XCTAssertEqual(
            KeyIdentityPresentation.serverNames(using: certificate, keys: [key], in: servers),
            ["Selected", "Through key"]
        )
    }

    func testPublicKeyLineOfAStoredKeyReadsBackAsTheSameKey() throws {
        let generated = try XCTUnwrap(OpenSSHPublicKeyParser.parse(KeyGenerator.generateEd25519(name: "deploy").publicKey))
        let key = KeyRecord(name: "Deploy", keyType: generated.type, keychainID: "key-id", publicKeyData: generated.data)

        let line = try XCTUnwrap(KeyIdentityPresentation.publicKeyLine(for: key))
        let parsed = try XCTUnwrap(OpenSSHPublicKeyParser.parse(line))
        XCTAssertEqual(parsed.type, "ssh-ed25519")
        XCTAssertEqual(parsed.data, generated.data)
        XCTAssertEqual(parsed.comment, "Deploy")

        key.publicKeyData = nil
        XCTAssertNil(KeyIdentityPresentation.publicKeyLine(for: key))
    }

    func testWipeWarnsAboutEveryDeviceOnlyWhenTheStoreSyncs() {
        let wording: [(SyncMode) -> String] = [
            SettingsEffectNotes.wipeTitle(syncMode:),
            SettingsEffectNotes.wipeButton(syncMode:),
            SettingsEffectNotes.wipeMessage(syncMode:),
            SettingsEffectNotes.wipeFooter(syncMode:),
        ]
        func namesOtherDevices(_ text: String) -> Bool {
            text.lowercased().contains("every device") || text.lowercased().contains("every other device")
        }
        for text in wording {
            XCTAssertTrue(namesOtherDevices(text(.appleCloud)), text(.appleCloud))
            XCTAssertFalse(namesOtherDevices(text(.localOnly)), text(.localOnly))
        }
        XCTAssertTrue(SettingsEffectNotes.wipeMessage(syncMode: .appleCloud).contains("iCloud"))
        XCTAssertFalse(SettingsEffectNotes.wipeMessage(syncMode: .localOnly).contains("iCloud"))
        XCTAssertTrue(SettingsEffectNotes.wipeMessage(syncMode: .localOnly).contains("Finished downloads"))
    }
}
