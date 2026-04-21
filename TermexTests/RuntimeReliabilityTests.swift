import SSHCore
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class RuntimeReliabilityTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        DiagnosticsLogStore.shared.clearAll()
        try? DiagnosticsArchiveBuilder.clearStoredDiagnostics()
        try? FileManager.default.removeItem(at: Log.liveLogFileURL)
    }

    func testAutoResumeReconnectBudgetAllowsMultipleAttempts() {
        var budget = TerminalSessionViewModel.AutoResumeReconnectBudget()

        XCTAssertFalse(budget.consume())

        budget.arm()
        XCTAssertTrue(budget.consume())
        XCTAssertTrue(budget.consume())
        XCTAssertTrue(budget.consume())
        XCTAssertFalse(budget.consume())

        budget.arm()
        budget.clear()
        XCTAssertFalse(budget.consume())
    }

    func testIdleTimeoutTracksLatestUserActivity() {
        let viewModel = TerminalSessionViewModel(
            server: ServerProfile(name: "Test", hostname: "example.com", username: "root")
        )
        let start = Date(timeIntervalSince1970: 100)

        viewModel.recordActivity(at: start)
        XCTAssertFalse(viewModel.hasExceededIdleTimeout(60, now: start.addingTimeInterval(59)))

        viewModel.recordActivity(at: start.addingTimeInterval(30))
        XCTAssertFalse(viewModel.hasExceededIdleTimeout(60, now: start.addingTimeInterval(89)))
        XCTAssertTrue(viewModel.hasExceededIdleTimeout(60, now: start.addingTimeInterval(91)))
    }

    func testPersistentTmuxDoesNotAutoReconnectAfterAttachFailure() {
        XCTAssertFalse(
            shouldAutoReconnectPersistentTmux(
                appInBackground: false,
                usePersistentTmux: true,
                pendingTmuxFailure: TmuxAttachResult.attachFailed
            )
        )
        XCTAssertTrue(
            shouldAutoReconnectPersistentTmux(
                appInBackground: false,
                usePersistentTmux: true,
                pendingTmuxFailure: nil
            )
        )
    }

    func testFirstConnectPhaseUsesDeterministicStatusCopy() {
        XCTAssertEqual(ConnectionPhase.resolvingConfig.statusText, "Resolving connection...")
        XCTAssertEqual(ConnectionPhase.awaitingTrust.statusText, "Waiting for host trust...")
        XCTAssertEqual(ConnectionPhase.authenticating.statusText, "Authenticating...")
        XCTAssertEqual(ConnectionPhase.openingShell.statusText, "Opening shell...")
        XCTAssertEqual(ConnectionPhase.failed.statusText, nil)
    }

    func testSSHConnectionTimeoutDefaultsFavorInteractiveTrustFlow() {
        XCTAssertEqual(SSHConnectionTimeouts.default.transportConnect, 15)
        XCTAssertEqual(SSHConnectionTimeouts.default.interactiveHandshake, 60)
        XCTAssertEqual(SSHConnectionTimeouts.default.shellChannelOpen, 15)
    }

    func testPersistentTmuxAutoReconnectDoesNotInjectDisconnectBanner() {
        XCTAssertNil(
            disconnectBannerMessage(
                appInBackground: false,
                shouldAttemptPersistentTmuxReconnect: true
            )
        )
        XCTAssertEqual(
            disconnectBannerMessage(
                appInBackground: false,
                shouldAttemptPersistentTmuxReconnect: false
            ),
            "\r\n\u{1b}[31m[Connection closed]\u{1b}[0m\r\n"
        )
    }

    func testTmuxAttachWindowSuppressesDeviceAttributeRepliesOnlyTemporarily() {
        let response = ArraySlice(Array("\u{1b}[?65;4;1;2;6;21;22;17;28c".utf8))

        XCTAssertFalse(
            shouldForwardTerminalGeneratedInput(
                now: Date(timeIntervalSince1970: 10),
                suppressTerminalDeviceAttributesUntil: Date(timeIntervalSince1970: 20),
                data: response
            )
        )
        XCTAssertTrue(
            shouldForwardTerminalGeneratedInput(
                now: Date(timeIntervalSince1970: 30),
                suppressTerminalDeviceAttributesUntil: Date(timeIntervalSince1970: 20),
                data: response
            )
        )
        XCTAssertTrue(
            shouldForwardTerminalGeneratedInput(
                now: Date(timeIntervalSince1970: 10),
                suppressTerminalDeviceAttributesUntil: Date(timeIntervalSince1970: 20),
                data: ArraySlice(Array("ls -la".utf8))
            )
        )
    }

    func testArchiveImportDeduplicatesKnownHostEndpoints() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            KnownHostRecord(
                hostname: "example.com",
                port: 22,
                keyFingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        )
        sourceContext.insert(
            KnownHostRecord(
                hostname: "example.com",
                port: 22,
                keyFingerprint: "SHA256:second",
                keyType: "ssh-ed25519"
            )
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(from: sourceContext, password: "secret")
        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)

        _ = try TermexArchiveTransfer.importArchive(
            from: archiveURL,
            password: "secret",
            into: targetContext
        )

        let knownHosts = try targetContext.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(knownHosts.count, 1)
        XCTAssertEqual(knownHosts[0].hostname, "example.com")
        XCTAssertEqual(knownHosts[0].port, 22)
        XCTAssertEqual(knownHosts[0].keyFingerprint, "SHA256:second")
    }

    func testArchiveImportSkipsConflictingKnownHostFingerprint() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            KnownHostRecord(
                hostname: "example.com",
                port: 22,
                keyFingerprint: "SHA256:imported",
                keyType: "ssh-ed25519"
            )
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(from: sourceContext, password: "secret")
        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)
        let localRecord = KnownHostRecord(
            hostname: "example.com",
            port: 22,
            keyFingerprint: "SHA256:local",
            keyType: "ssh-ed25519"
        )
        targetContext.insert(localRecord)
        try targetContext.save()

        _ = try TermexArchiveTransfer.importArchive(
            from: archiveURL,
            password: "secret",
            into: targetContext
        )

        let knownHosts = try targetContext.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(knownHosts.count, 1)
        XCTAssertEqual(knownHosts[0].keyFingerprint, "SHA256:local")
    }

    func testArchiveImportRollsBackSecureWritesOnFailure() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)

        let passwordKeychainID = UUID().uuidString
        try LocalSecureStore.save(id: passwordKeychainID, data: Data("pw".utf8))
        defer { LocalSecureStore.delete(id: passwordKeychainID) }

        let privateKeyID = UUID().uuidString
        try LocalSecureStore.saveSensitive(id: privateKeyID, data: Data("private-key".utf8))
        defer { LocalSecureStore.delete(id: privateKeyID) }

        let server = ServerProfile(
            name: "Test",
            hostname: "example.com",
            username: "root",
            passwordKeychainID: passwordKeychainID
        )
        let key = KeyRecord(
            name: "Test Key",
            keyType: "ed25519",
            keychainID: privateKeyID
        )
        sourceContext.insert(server)
        sourceContext.insert(key)
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(from: sourceContext, password: "secret")
        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)
        let secureStore = FailingSecureStore(failAfterSaveCount: 1)

        XCTAssertThrowsError(
            try TermexArchiveTransfer.importArchive(
                from: archiveURL,
                password: "secret",
                into: targetContext,
                secureStore: secureStore.archiveSecureStore
            )
        )

        XCTAssertTrue(secureStore.storage.isEmpty)
        XCTAssertTrue(try targetContext.fetch(FetchDescriptor<ServerProfile>()).isEmpty)
        XCTAssertTrue(try targetContext.fetch(FetchDescriptor<KeyRecord>()).isEmpty)
    }

    func testResumeTargetRoundTripsDispositionAndLoadsLegacyData() throws {
        defer { SessionResumeStore.clear() }

        let target = ResumeTarget(
            serverIDs: [UUID(uuidString: "11111111-1111-1111-1111-111111111111")!],
            primaryServerID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            disposition: .tmux(
                serverID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                workspaceID: nil,
                sessionName: nil
            ),
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 100)
        )

        SessionResumeStore.save(target)
        let loaded = SessionResumeStore.load()
        XCTAssertEqual(loaded, target)

        let legacyPayload: [String: Any] = [
            "serverIDs": ["22222222-2222-2222-2222-222222222222"],
            "primaryServerID": "22222222-2222-2222-2222-222222222222",
            "expectsPersistentTmux": true,
            "lastUpdatedAt": 100
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyPayload)
        UserDefaults.standard.set(legacyData, forKey: SessionResumeStore.storageKey)

        let legacyLoaded = SessionResumeStore.load()
        XCTAssertEqual(
            legacyLoaded?.serverIDs,
            [UUID(uuidString: "22222222-2222-2222-2222-222222222222")!]
        )
        XCTAssertEqual(
            legacyLoaded?.primaryServerID,
            UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        )
        XCTAssertEqual(legacyLoaded?.expectsPersistentTmux, true)
        XCTAssertEqual(
            legacyLoaded?.disposition,
            .tmux(
                serverID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
                workspaceID: nil,
                sessionName: nil
            )
        )
    }

    func testArchiveImportRejectsFutureManifestVersion() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            ServerProfile(
                name: "Test",
                hostname: "example.com",
                username: "root"
            )
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(from: sourceContext, password: "secret")
        let tamperedURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent("future-\(archiveURL.lastPathComponent)")

        let archiveData = try Data(contentsOf: archiveURL)
        let archiveObject = try JSONSerialization.jsonObject(with: archiveData)
        guard var archiveJSON = archiveObject as? [String: Any],
              var manifest = archiveJSON["manifest"] as? [String: Any]
        else {
            XCTFail("Archive shape changed")
            return
        }
        manifest["archiveVersion"] = 999
        archiveJSON["manifest"] = manifest
        let tamperedData = try JSONSerialization.data(withJSONObject: archiveJSON)
        try tamperedData.write(to: tamperedURL, options: .atomic)

        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)

        XCTAssertThrowsError(
            try TermexArchiveTransfer.importArchive(
                from: tamperedURL,
                password: "secret",
                into: targetContext
            )
        ) { error in
            guard case .futureArchiveVersion(999) = error as? TermexArchiveTransferError else {
                return XCTFail("Wrong error: \(error)")
            }
        }
    }

    func testArchiveImportRejectsUnsupportedIterationCount() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            ServerProfile(
                name: "Test",
                hostname: "example.com",
                username: "root"
            )
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(from: sourceContext, password: "secret")
        let tamperedURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent("iterations-\(archiveURL.lastPathComponent)")
        let archiveData = try Data(contentsOf: archiveURL)
        let archiveObject = try JSONSerialization.jsonObject(with: archiveData)
        guard var archiveJSON = archiveObject as? [String: Any],
              var envelope = archiveJSON["envelope"] as? [String: Any]
        else {
            XCTFail("Archive shape changed")
            return
        }
        envelope["iterations"] = 5_000_000
        archiveJSON["envelope"] = envelope
        let tamperedData = try JSONSerialization.data(withJSONObject: archiveJSON)
        try tamperedData.write(to: tamperedURL, options: .atomic)

        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)

        XCTAssertThrowsError(
            try TermexArchiveTransfer.importArchive(
                from: tamperedURL,
                password: "secret",
                into: targetContext
            )
        ) { error in
            guard case .unsupportedSecurityParameters = error as? TermexArchiveTransferError else {
                return XCTFail("Wrong error: \(error)")
            }
        }
    }

    func testDiagnosticsArchiveIncludesMirroredLogFile() throws {
        Log.sessionInfo("mirror me")
        try Log.flushMirroredLogs()

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "app",
                serverID: nil,
                connectionReport: nil,
                transcript: nil
            )
        )
        let mirroredLogURL = archiveURL.appendingPathComponent("app-log.txt")

        XCTAssertTrue(FileManager.default.fileExists(atPath: mirroredLogURL.path))
        let contents = try String(contentsOf: mirroredLogURL, encoding: .utf8)
        XCTAssertTrue(contents.contains("mirror me"))
    }

    func testServerScopedDiagnosticsArchiveFiltersMirroredLogs() throws {
        let keepID = UUID()
        let dropID = UUID()
        Log.sessionInfo("keep me", serverID: keepID)
        Log.sessionInfo("drop me", serverID: dropID)
        try Log.flushMirroredLogs()

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "server",
                serverID: keepID,
                connectionReport: nil,
                transcript: nil
            )
        )
        let mirroredLogURL = archiveURL.appendingPathComponent("app-log.txt")

        XCTAssertTrue(FileManager.default.fileExists(atPath: mirroredLogURL.path))
        let contents = try String(contentsOf: mirroredLogURL, encoding: .utf8)
        XCTAssertTrue(contents.contains("keep me"))
        XCTAssertFalse(contents.contains("drop me"))
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}

private final class FailingSecureStore: @unchecked Sendable {
    private let lock = NSLock()
    private var backingStorage: [String: Data] = [:]
    private let failAfterSaveCount: Int
    private var saveCount = 0

    init(failAfterSaveCount: Int) {
        self.failAfterSaveCount = failAfterSaveCount
    }

    var storage: [String: Data] {
        lock.withLock { backingStorage }
    }

    var archiveSecureStore: TermexArchiveSecureStore {
        TermexArchiveSecureStore(
            read: { [self] id in
                storage[id]
            },
            presenceStatus: { [self] id in
                storage[id] == nil ? .missing : .present
            },
            save: { [self] id, data in
                try save(id: id, data: data)
            },
            saveSensitive: { [self] id, data in
                try save(id: id, data: data)
            },
            delete: { [self] id in
                lock.withLock {
                    _ = backingStorage.removeValue(forKey: id)
                }
            }
        )
    }

    private func save(id: String, data: Data) throws {
        try lock.withLock {
            if saveCount >= failAfterSaveCount {
                throw TestFailure.injected
            }
            saveCount += 1
            backingStorage[id] = data
        }
    }

    private enum TestFailure: Error {
        case injected
    }
}
