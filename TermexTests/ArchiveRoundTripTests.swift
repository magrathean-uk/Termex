import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import Termex

/// What an archive carries, what it says about the parts it lacks, and that released versions
/// can still read it.
@MainActor
final class ArchiveRoundTripTests: XCTestCase {
    private static let password = "archive-password"

    private static var noSSHConfig: TermexArchiveImportOptions {
        var options = TermexArchiveImportOptions()
        options.configLookup = { _ in nil }
        return options
    }

    /// Exports `source` and imports it into an empty device.
    private func transfer(
        _ source: ModelContext, store sourceStore: ArchiveImportMemoryStore
    ) throws -> (context: ModelContext, store: ArchiveImportMemoryStore, summary: TermexImportSummary) {
        let url = try TermexArchiveTransfer.exportArchive(
            from: source, password: Self.password, secureStore: sourceStore.adapter, in: try makeOwnedFolder()
        )
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: Self.password, into: context, secureStore: store.adapter, options: Self.noSSHConfig
        )
        return (context, store, summary)
    }

    // MARK: Servers

    private typealias FieldReader = (ServerProfile, ArchiveImportMemoryStore) -> String

    /// One entry for each stored field of a server. A new field needs a place in the archive and an
    /// entry here. Identifiers of Keychain items are per device, so those two compare the secrets.
    private var serverFields: [String: FieldReader] {
        var fields: [String: FieldReader] = [:]
        fields["id"] = { server, _ in server.id.uuidString }
        fields["name"] = { server, _ in server.name }
        fields["hostname"] = { server, _ in server.hostname }
        fields["port"] = { server, _ in String(server.port) }
        fields["username"] = { server, _ in server.username }
        fields["passwordKeychainID"] = { server, store in
            String(describing: server.passwordKeychainID.flatMap { store.value($0) })
        }
        fields["authModeRaw"] = { server, _ in server.authModeRaw }
        fields["preferredKeyIDsData"] = { server, store in
            String(describing: server.preferredKeyIDs.map { store.value($0) })
        }
        fields["preferredCertificateIDsData"] = { server, _ in String(describing: server.preferredCertificateIDs) }
        fields["identitiesOnly"] = { server, _ in String(server.identitiesOnly) }
        fields["portForwardsData"] = { server, _ in String(describing: server.portForwards) }
        fields["jumpHostID"] = { server, _ in String(describing: server.jumpHostID) }
        fields["usePersistentTmux"] = { server, _ in String(server.usePersistentTmux) }
        fields["tmuxWorkingDirectory"] = { server, _ in String(describing: server.tmuxWorkingDirectory) }
        fields["startupCommand"] = { server, _ in String(describing: server.startupCommand) }
        fields["startupSnippetIDsData"] = { server, _ in String(describing: server.startupSnippetIDs) }
        fields["startupSnippetCommandsData"] = { server, _ in String(describing: server.startupSnippetCommands) }
        fields["environmentVariablesData"] = { server, _ in String(describing: server.environmentVariables) }
        fields["connectionTransportRaw"] = { server, _ in String(describing: server.connectionTransportRaw) }
        fields["terminalTypeOverride"] = { server, _ in String(describing: server.terminalTypeOverride) }
        fields["textEncodingRaw"] = { server, _ in String(describing: server.textEncodingRaw) }
        fields["mouseReportingOverride"] = { server, _ in String(describing: server.mouseReportingOverride) }
        fields["optionAsMetaOverride"] = { server, _ in String(describing: server.optionAsMetaOverride) }
        fields["deleteSendsBackspaceOverride"] = { server, _ in String(describing: server.deleteSendsBackspaceOverride) }
        fields["forceLineModeOverride"] = { server, _ in String(describing: server.forceLineModeOverride) }
        fields["allowClipboardWritingOverride"] = { server, _ in String(describing: server.allowClipboardWritingOverride) }
        fields["closeOnDisconnectOverride"] = { server, _ in String(describing: server.closeOnDisconnectOverride) }
        fields["keepAliveIntervalOverride"] = { server, _ in String(describing: server.keepAliveIntervalOverride) }
        fields["sshfpCheckOverride"] = { server, _ in String(describing: server.sshfpCheckOverride) }
        fields["agentForwardingOverride"] = { server, _ in String(describing: server.agentForwardingOverride) }
        fields["isFavorite"] = { server, _ in String(server.isFavorite) }
        return fields
    }

    func testEveryStoredServerFieldSurvivesExportAndImport() throws {
        let entity = try XCTUnwrap(TermexModelSchemas.synced.entities.first { $0.name == "ServerProfile" })
        let fields = serverFields
        XCTAssertEqual(
            Set(entity.attributes.map(\.name)), Set(fields.keys),
            "a new stored field needs a place in the archive, or a reason here why it has none"
        )

        let source = try ArchiveImportFixture.makeContext()
        let sourceStore = ArchiveImportMemoryStore()
        source.insert(KeyRecord(name: "Key", keyType: "ssh-ed25519", keychainID: "source-key"))
        sourceStore.seed("source-key", "PRIVATE KEY")
        sourceStore.seed("source-password", "hunter2")
        let server = ServerProfile(
            name: "Full", hostname: "host.example", port: 2222, username: "deploy",
            passwordKeychainID: "source-password", authModeRaw: AuthMode.auto.rawValue, identitiesOnly: true,
            jumpHostID: UUID(), usePersistentTmux: true, tmuxWorkingDirectory: "/srv", startupCommand: "uptime",
            connectionTransportRaw: ConnectionTransport.removedMoshRawValue, terminalTypeOverride: "vt220",
            textEncodingRaw: TerminalTextEncoding.isoLatin1.rawValue, mouseReportingOverride: false,
            optionAsMetaOverride: true, deleteSendsBackspaceOverride: false, forceLineModeOverride: true,
            allowClipboardWritingOverride: false, closeOnDisconnectOverride: true, keepAliveIntervalOverride: 45,
            sshfpCheckOverride: true, agentForwardingOverride: true, isFavorite: true
        )
        server.preferredKeyIDs = ["source-key"]
        server.preferredCertificateIDs = [UUID()]
        server.portForwards = [PortForwardConfig(type: .local, bindPort: 8080, targetPort: 80)]
        server.startupSnippetIDs = [UUID()]
        server.startupSnippetCommands = ["date"]
        server.environmentVariables = [ServerEnvironmentVariable(key: "LANG", value: "C", enabled: false)]
        source.insert(server)
        try source.save()

        let target = try transfer(source, store: sourceStore)
        let imported = try XCTUnwrap(try target.context.fetch(FetchDescriptor<ServerProfile>()).first)
        let untouched = ServerProfile(name: "", hostname: "", username: "")
        for (name, read) in fields {
            XCTAssertNotEqual(read(server, sourceStore), read(untouched, sourceStore), "\(name) needs a value in this test")
            XCTAssertEqual(read(imported, target.store), read(server, sourceStore), name)
        }
        XCTAssertFalse(target.summary.summaryText.contains("older version"), target.summary.summaryText)
        XCTAssertTrue(target.summary.summaryText.contains("App settings are never part of an archive."))
        XCTAssertTrue(
            target.summary.summaryText.contains("Agent forwarding is now on for 1 server"), target.summary.summaryText
        )
    }

    func testAServerSavedWithMoshKeepsItsStoredValueThroughArchivesAndConnectsBySSH() throws {
        var context = try ArchiveImportFixture.makeContext()
        var store = ArchiveImportMemoryStore()
        context.insert(ServerProfile(
            name: "Old", hostname: "host.example", username: "deploy",
            connectionTransportRaw: ConnectionTransport.removedMoshRawValue
        ))
        try context.save()

        // Twice: an imported server must export the value again.
        for _ in 0..<2 {
            (context, store, _) = try transfer(context, store: store)
            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            XCTAssertEqual(server.connectionTransportRaw, ConnectionTransport.removedMoshRawValue)
            XCTAssertEqual(server.connectionTransport, .ssh)
            XCTAssertEqual(TerminalTransportRegistry(sshTransport: .live).transport(for: server).kind, .ssh)
        }
    }

    func testOnlyAnArchiveThatKnowsTheSettingsChangesThem() throws {
        let serverID = UUID()
        for knowsSettings in [true, false] {
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(
                id: serverID, name: "Local", hostname: "host.example", username: "deploy",
                connectionTransportRaw: ConnectionTransport.removedMoshRawValue, mouseReportingOverride: true, isFavorite: true
            ))
            try context.save()
            // Absent inside the settings means "not set"; absent settings mean "not known".
            let url = try ArchiveImportFixture.writeArchive(servers: [ArchiveImportFixture.server(
                id: serverID, name: "From archive",
                settings: knowsSettings ? ["isFavorite": false, "mouseReportingOverride": false] : nil
            )])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context,
                secureStore: ArchiveImportMemoryStore().adapter, options: Self.noSSHConfig
            )

            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            XCTAssertEqual(server.name, "From archive")
            XCTAssertEqual(server.connectionTransportRaw, knowsSettings ? nil : ConnectionTransport.removedMoshRawValue)
            XCTAssertEqual(server.mouseReportingOverride, !knowsSettings)
            XCTAssertEqual(server.isFavorite, !knowsSettings)
            XCTAssertEqual(
                summary.summaryText.contains("favourite mark of 1 server"), !knowsSettings, summary.summaryText
            )
        }
    }

    func testAgentForwardingFollowsTheArchiveForItsOwnDestination() throws {
        let serverID = UUID()
        let variants: [(local: Bool, archived: Bool?, hostname: String, expected: Bool?, note: String?)] = [
            (true, true, "other.example", true, "Agent forwarding is now on for 1 server"),
            (true, nil, "other.example", false, "Switched off agent forwarding for 1 server"),
            (true, true, "host.example", true, nil),
            (true, nil, "host.example", nil, nil),
            // Switched off here: unset would let ssh_config switch it on.
            (false, nil, "host.example", false, nil),
            (false, nil, "other.example", false, nil)
        ]
        for variant in variants {
            let label = "\(variant.local) \(String(describing: variant.archived)) \(variant.hostname)"
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(
                id: serverID, name: "Local", hostname: "host.example", username: "deploy",
                agentForwardingOverride: variant.local
            ))
            try context.save()
            var settings: [String: Any] = ["isFavorite": false]
            if let archived = variant.archived {
                settings["agentForwardingOverride"] = archived
            }
            let url = try ArchiveImportFixture.writeArchive(servers: [ArchiveImportFixture.server(
                id: serverID, name: "Local", hostname: variant.hostname, settings: settings
            )])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context,
                secureStore: ArchiveImportMemoryStore().adapter, options: Self.noSSHConfig
            )

            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            XCTAssertEqual(server.agentForwardingOverride, variant.expected, label)
            if let note = variant.note {
                XCTAssertTrue(summary.summaryText.contains(note), summary.summaryText)
            } else {
                XCTAssertFalse(summary.summaryText.lowercased().contains("forwarding"), summary.summaryText)
            }
        }
    }

    // MARK: Snippets

    func testSnippetsSurviveExportAndImport() throws {
        let source = try ArchiveImportFixture.makeContext()
        let snippet = Snippet(
            name: "Disk", command: "df -h", createdAt: Date(timeIntervalSince1970: 1_000), sortOrder: 3,
            insertModeRaw: SnippetInsertMode.insert.rawValue, sendModeRaw: SnippetSendMode.controlM.rawValue
        )
        source.insert(snippet)
        try source.save()

        let target = try transfer(source, store: ArchiveImportMemoryStore())
        let imported = try XCTUnwrap(try target.context.fetch(FetchDescriptor<Snippet>()).first)
        XCTAssertEqual(imported.id, snippet.id)
        XCTAssertEqual(imported.name, "Disk")
        XCTAssertEqual(imported.command, "df -h")
        XCTAssertEqual(imported.createdAt, snippet.createdAt)
        XCTAssertEqual(imported.sortOrder, 3)
        XCTAssertEqual(imported.insertMode, .insert)
        XCTAssertEqual(imported.sendMode, .controlM)
        XCTAssertTrue(target.summary.summaryText.contains("1 snippet"), target.summary.summaryText)
    }

    func testAnArchiveWithoutSnippetsKeepsThoseOnTheDeviceAndSaysSo() throws {
        let context = try ArchiveImportFixture.makeContext()
        context.insert(Snippet(name: "Local", command: "date"))
        try context.save()
        let url = try ArchiveImportFixture.writeArchive()
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )
        XCTAssertEqual(try context.fetch(FetchDescriptor<Snippet>()).map(\.name), ["Local"])
        XCTAssertTrue(summary.summaryText.contains("It holds no snippets."), summary.summaryText)
    }

    // MARK: Known hosts

    func testKnownHostsKeepAKeyLineOnlyWhenItIsThePinnedKey() throws {
        let line = String(KeyGenerator.generateEd25519(name: "host").publicKey)
        let otherLine = String(KeyGenerator.generateEd25519(name: "other").publicKey)
        let blob = try XCTUnwrap(OpenSSHPublicKeyParser.parse(line)).data
        let padded = "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString()
        let unpadded = String(padded.dropLast())
        for (archivedLine, isKept) in [(line, true), (otherLine, false)] {
            let context = try ArchiveImportFixture.makeContext()
            let url = try ArchiveImportFixture.writeArchive(knownHosts: [ArchiveImportFixture.knownHost(
                id: UUID(), hostname: "host.example", fingerprint: unpadded, publicKeyLine: archivedLine
            )])
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context,
                secureStore: ArchiveImportMemoryStore().adapter
            )

            let host = try XCTUnwrap(try context.fetch(FetchDescriptor<KnownHostRecord>()).first)
            XCTAssertEqual(host.keyFingerprint, padded, "stored in the form that connecting stores")
            XCTAssertEqual(host.publicKeyLine, isKept ? line : nil)
        }
    }

    func testKnownHostKeyLineSurvivesExportAndImport() throws {
        let line = String(KeyGenerator.generateEd25519(name: "host").publicKey)
        let blob = try XCTUnwrap(OpenSSHPublicKeyParser.parse(line)).data
        let source = try ArchiveImportFixture.makeContext()
        source.insert(KnownHostRecord(
            hostname: "host.example", port: 22,
            keyFingerprint: "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString(),
            keyType: "ssh-ed25519", publicKeyLine: line
        ))
        try source.save()

        let target = try transfer(source, store: ArchiveImportMemoryStore())
        XCTAssertEqual(try target.context.fetch(FetchDescriptor<KnownHostRecord>()).map(\.publicKeyLine), [line])
    }

    // MARK: Keys

    func testAPassphraseWithoutItsKeyReplacesNothingThisDeviceHolds() throws {
        for deviceHoldsSecrets in [true, false] {
            let keyID = UUID()
            let context = try ArchiveImportFixture.makeContext()
            context.insert(KeyRecord(
                id: keyID, name: "Local", keyType: "ssh-ed25519", keychainID: "local-key",
                passphraseKeychainID: "local-passphrase"
            ))
            try context.save()
            let store = ArchiveImportMemoryStore()
            if deviceHoldsSecrets {
                store.seed("local-key", "PRIVATE KEY")
                store.seed("local-passphrase", "local")
            }
            let url = try ArchiveImportFixture.writeArchive(
                keys: [ArchiveImportFixture.key(id: keyID, name: "Renamed", passphraseData: Data("archived".utf8))]
            )
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
            )

            XCTAssertEqual(store.value("local-passphrase"), deviceHoldsSecrets ? "local" : "archived")
            XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).map(\.name), ["Renamed"])
            XCTAssertEqual(summary.plan.entries.first?.secrets.last, .init(
                kind: .passphrase, action: deviceHoldsSecrets ? .keepExisting : .store
            ))
        }
    }

    func testSecureEnclaveKeyThisDeviceCannotOpenIsLeftOutAndNamed() throws {
        for canOpen in [false, true] {
            let context = try ArchiveImportFixture.makeContext()
            let store = ArchiveImportMemoryStore()
            var options = Self.noSSHConfig
            if canOpen {
                options.canOpenSecureEnclaveKey = { _ in true }
            }
            // The live check runs in the first round: the reference is not one of this device.
            let url = try ArchiveImportFixture.writeArchive(keys: [ArchiveImportFixture.key(
                id: UUID(), name: "Enclave", privateKeyData: Data("termex-secure-enclave-p256-v1\nabc".utf8)
            )])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context,
                secureStore: store.adapter, options: options
            )

            XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).count, canOpen ? 1 : 0)
            XCTAssertEqual(
                summary.summaryText.contains("Left out 1 Secure Enclave key that this device cannot open: Enclave."),
                !canOpen, summary.summaryText
            )
        }
    }

    // MARK: File format

    func testArchiveStaysReadableForReleasedVersions() throws {
        let source = try ArchiveImportFixture.makeContext()
        source.insert(ServerProfile(name: "Server", hostname: "host.example", username: "deploy"))
        source.insert(Snippet(name: "Disk", command: "df -h"))
        try source.save()
        let url = try TermexArchiveTransfer.exportArchive(
            from: source, password: Self.password, secureStore: ArchiveImportMemoryStore().adapter,
            in: try makeOwnedFolder()
        )

        let (document, payload) = try ArchiveImportFixture.readExport(from: url, password: Self.password)
        let manifest = try XCTUnwrap(document["manifest"] as? [String: Any])
        let envelope = try XCTUnwrap(document["envelope"] as? [String: Any])
        XCTAssertEqual(manifest["archiveVersion"] as? Int, 2)
        XCTAssertEqual(payload["version"] as? Int, 2)
        XCTAssertEqual(envelope["iterations"] as? Int, 500_000, "released versions refuse more")
        // Released versions compare these counts, and know no others.
        XCTAssertEqual(manifest["counts"] as? [String: Int], [
            "servers": 1, "keys": 0, "certificates": 0, "knownHosts": 0, "workplaces": 0
        ])
        XCTAssertNotNil(manifest["checksum"])
        // Unknown bytes in the payload keep the public digest from confirming a guess about it.
        let digestSalt = try XCTUnwrap((payload["digestSalt"] as? String).flatMap { Data(base64Encoded: $0) })
        XCTAssertEqual(digestSalt.count, 32)
    }

    func testImportAcceptsAHigherRoundCountUpToALimit() throws {
        let context = try ArchiveImportFixture.makeContext()
        for (iterations, isAccepted) in [(600_000, true), (2_000_001, false)] {
            let url = try ArchiveImportFixture.writeArchive(iterations: iterations)
            defer { try? FileManager.default.removeItem(at: url) }
            let result = Result {
                try TermexArchiveTransfer.importArchive(
                    from: url, password: ArchiveImportFixture.password, into: context,
                    secureStore: ArchiveImportMemoryStore().adapter
                )
            }
            XCTAssertEqual((try? result.get()) != nil, isAccepted, "\(iterations)")
        }
    }

    // MARK: Password

    func testShortPasswordIsRefusedForAnExportButStillOpensAnOldArchive() throws {
        let context = try ArchiveImportFixture.makeContext()
        let folder = try makeOwnedFolder()
        for password in ["short", "elevenchars", "  elevenchars  "] {
            XCTAssertThrowsError(try TermexArchiveTransfer.exportArchive(
                from: context, password: password, secureStore: ArchiveImportMemoryStore().adapter, in: folder
            )) { error in
                guard case .passwordTooShort(minimum: 12) = error as? TermexArchiveTransferError else {
                    return XCTFail("Wrong error: \(error)")
                }
            }
        }

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: UUID(), name: "Old")], password: "x"
        )
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: "x", into: context, secureStore: ArchiveImportMemoryStore().adapter
        )
        XCTAssertEqual(try context.fetch(FetchDescriptor<ServerProfile>()).map(\.name), ["Old"])
    }

    // MARK: Size

    func testSizeLimitIncludesItsLastByteAndImportFollowsIt() throws {
        let limit = TermexArchiveTransfer.maximumArchiveBytes
        XCTAssertEqual(limit, 8 * 1024 * 1024)
        let context = try ArchiveImportFixture.makeContext()

        for (size, isAllowed) in [(limit - 1, true), (limit, true), (limit + 1, false)] {
            XCTAssertEqual(TermexArchiveTransfer.isWithinSizeLimit(size), isAllowed, "\(size)")

            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).termexarchive")
            try Data(count: size).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertThrowsError(try TermexArchiveTransfer.importArchive(
                from: url, password: Self.password, into: context, secureStore: ArchiveImportMemoryStore().adapter
            )) { error in
                // The zeros are no archive, so a file that passes the size check fails after it.
                switch error as? TermexArchiveTransferError {
                case .invalidArchive: XCTAssertTrue(isAllowed, "\(size)")
                case .archiveTooLarge: XCTAssertFalse(isAllowed, "\(size)")
                default: XCTFail("Wrong error: \(error)")
                }
            }
        }
    }

    func testEveryExportImportsAgainAndATooLargeOneLeavesNoFile() async throws {
        let folder = try makeOwnedFolder()

        // 6 MiB is below the limit before the encryption and its Base64 text, and above it after them.
        let mebibyte = 1024 * 1024
        for (length, isExported) in [
            (mebibyte, true), (4 * mebibyte, true), (6_000_000, true), (6 * mebibyte, false), (9 * mebibyte, false)
        ] {
            let source = try ArchiveImportFixture.makeContext()
            let command = String(repeating: "a", count: length)
            source.insert(Snippet(name: "Long", command: command))
            try source.save()

            // The same path as the share sheet.
            let url: URL
            do {
                url = try await TermexArchiveTransfer.exportArchiveInBackground(
                    from: source, password: Self.password, in: folder
                )
            } catch TermexArchiveTransferError.exportTooLarge(let maximumBytes) {
                XCTAssertFalse(isExported, "\(length)")
                XCTAssertEqual(maximumBytes, TermexArchiveTransfer.maximumArchiveBytes)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "\(length)")
                continue
            }
            // With the folder of the export, so that only a failed one can leave something.
            defer { ExportFolder.remove(url) }
            XCTAssertTrue(isExported, "\(length)")

            let target = try ArchiveImportFixture.makeContext()
            _ = try TermexArchiveTransfer.importArchive(
                from: url, password: Self.password, into: target,
                secureStore: ArchiveImportMemoryStore().adapter, options: Self.noSSHConfig
            )
            let imported = try target.fetch(FetchDescriptor<Snippet>()).map(\.command)
            // Not XCTAssertEqual, which would print megabytes.
            XCTAssertTrue(imported == [command], "\(length)")
        }
    }

    // MARK: Background work and leftovers

    func testCancelledImportChangesNothing() async throws {
        let context = try ArchiveImportFixture.makeContext()
        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: UUID(), name: "Imported")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ArchiveImportMemoryStore()

        let cancelled = Task {
            _ = try await TermexArchiveTransfer.importArchiveInBackground(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
            )
        }
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("Expected the import to stop")
        } catch is CancellationError {}
        XCTAssertTrue(try context.fetch(FetchDescriptor<ServerProfile>()).isEmpty)

        let summary = try await TermexArchiveTransfer.importArchiveInBackground(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )
        XCTAssertEqual(summary.insertedServers, 1)
    }

    func testLeftoverArchiveStaysOutOfBackupsAndIsRemovedAtLaunch() throws {
        let base = makeExportFolder()
        let url = try export(in: base)
        let folder = url.deletingLastPathComponent()
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let unfinished = folder.appendingPathComponent(".unfinished")
        try Data("synthetic".utf8).write(to: unfinished)

        TermexArchiveTransfer.removeLeftoverArchives(in: base)

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unfinished.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.path))
    }

    /// The host app may hold archives of its own, in the folder of today or in the one of earlier versions.
    func testExportAndCleanupInAnotherFolderLeaveTheAppsFilesAlone() throws {
        let ownFiles = try [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory].map {
            try makeOwnedFile(in: $0)
        }
        let folder = makeExportFolder()

        _ = try export(in: folder)
        TermexArchiveTransfer.removeLeftoverArchives(in: folder)

        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        for file in ownFiles {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), file.path)
        }
    }

    /// A file of this test in an archive folder of the app. Only this file goes afterwards, and the folder when the
    /// test had to create it.
    private func makeOwnedFile(in directory: FileManager.SearchPathDirectory) throws -> URL {
        let folder = try XCTUnwrap(FileManager.default.urls(for: directory, in: .userDomainMask).first)
            .appendingPathComponent("TermexServerArchives", isDirectory: true)
        let isNew = !FileManager.default.fileExists(atPath: folder.path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("ArchiveRoundTripTests-\(UUID().uuidString)")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: file)
            // Refuses a folder that is not empty.
            if isNew { rmdir(folder.path) }
        }
        try Data("synthetic".utf8).write(to: file)
        return file
    }

    // MARK: Exports at the same moment

    /// A folder that only one test uses, and one instant for all its exports.
    private static let instant = Date(timeIntervalSince1970: 1_700_000_000.1)

    private func makeExportFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveRoundTripTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func export(in folder: URL) throws -> URL {
        try TermexArchiveTransfer.exportArchive(
            from: ArchiveImportFixture.makeContext(), password: Self.password,
            secureStore: ArchiveImportMemoryStore().adapter, in: folder, now: Self.instant
        )
    }

    func testExportsAtTheSameMomentKeepTheirOwnFiles() throws {
        let folder = makeExportFolder()
        let first = try export(in: folder)
        let firstData = try Data(contentsOf: first)

        let second = try export(in: folder)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.lastPathComponent, "2023-11-14T22-13-20Z.termexarchive")
        XCTAssertEqual(second.lastPathComponent, first.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: first), firstData)
        // What a closing share sheet does.
        ExportFolder.remove(second)
        XCTAssertEqual(try Data(contentsOf: first), firstData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testCancelledOrFailedExportLeavesTheOtherUsable() async throws {
        let folder = makeExportFolder()
        let first = try export(in: folder)
        let firstData = try Data(contentsOf: first)
        let context = try ArchiveImportFixture.makeContext()

        let cancelled = Task {
            try await TermexArchiveTransfer.exportArchiveInBackground(
                from: context, password: Self.password, in: folder, now: Self.instant
            )
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Expected the export to stop")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: first), firstData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try export(in: folder))
        XCTAssertEqual(try Data(contentsOf: first), firstData)
    }

    /// Earlier versions wrote the file straight into the folder.
    func testExportRemovesOldArchivesOfBothLayouts() throws {
        let folder = makeExportFolder()
        let old = try export(in: folder).deletingLastPathComponent()
        let legacy = folder.appendingPathComponent("2023-11-14T22-13-20Z.termexarchive")
        try Data("synthetic".utf8).write(to: legacy)
        for item in [old, legacy] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -25 * 60 * 60)], ofItemAtPath: item.path
            )
        }

        let kept = try export(in: folder)

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path),
            [kept.deletingLastPathComponent().lastPathComponent]
        )
    }
}
