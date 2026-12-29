import SSHCore
import SwiftData
import SwiftUI
import XCTest
@testable import Termex
import TerminalKit

@MainActor
final class SettingsModuleTests: XCTestCase {
    func testSettingsStoreLoadsDefaultsAndSavesTypedValues() {
        let defaults = RecordingDefaults()
        defaults.doubles["terminalFontSize"] = 18
        defaults.strings["terminalFontName"] = "SF Mono"
        defaults.strings["terminalColorScheme"] = TerminalColorScheme.solarizedDark.rawValue
        defaults.strings[TerminalRenderingBackend.userDefaultsKey] = TerminalRenderingBackend.swiftTerm.rawValue
        defaults.bools["keepScreenAwakeDuringSession"] = true
        defaults.bools["keepAliveEnabled"] = false
        defaults.ints["keepAliveInterval"] = 60
        defaults.ints["connectionTimeout"] = 30
        defaults.stringArrays["extraKeyIDs"] = ["escape", "tab"]
        defaults.strings["passphraseLifetime"] = PassphraseLifetime.never.rawValue
        defaults.strings["idleTimeout"] = IdleTimeout.fifteenMinutes.rawValue
        defaults.strings["bellMode"] = BellMode.both.rawValue
        defaults.strings["linkHandlingMode"] = LinkHandlingMode.confirmAll.rawValue
        defaults.strings[SyncMode.defaultsKey] = SyncMode.localOnly.rawValue
        defaults.bools["defaultAllowClipboardWriting"] = false

        let store = AppSettingsDefaultsStore(defaults: defaults.adapter, environment: [:])
        let values = store.load()

        XCTAssertEqual(values.terminalFontSize, 18)
        XCTAssertEqual(values.terminalFontName, "SF Mono")
        XCTAssertEqual(values.terminalColorScheme, .solarizedDark)
        XCTAssertEqual(values.terminalRenderingBackend, .swiftTerm)
        XCTAssertTrue(values.keepScreenAwakeDuringSession)
        XCTAssertFalse(values.keepAliveEnabled)
        XCTAssertEqual(values.keepAliveInterval, 60)
        XCTAssertEqual(values.connectionTimeout, 30)
        XCTAssertEqual(values.extraKeyIDs, ["escape", "tab"])
        XCTAssertEqual(values.passphraseLifetime, .never)
        XCTAssertEqual(values.idleTimeout, .fifteenMinutes)
        XCTAssertEqual(values.bellMode, .both)
        XCTAssertEqual(values.linkHandlingMode, .confirmAll)
        XCTAssertEqual(values.syncMode, .localOnly)
        XCTAssertFalse(values.defaultAllowClipboardWriting)

        store.saveTerminalFontSize(20)
        store.saveTerminalFontName("Menlo")
        store.saveTerminalColorScheme(.paper)
        store.saveKeepAliveEnabled(true)
        store.saveExtraKeyIDs(["control"])
        store.saveDefaultAllowClipboardWriting(true)

        XCTAssertEqual(defaults.doubles["terminalFontSize"], 20)
        XCTAssertEqual(defaults.strings["terminalFontName"], "Menlo")
        XCTAssertEqual(defaults.strings["terminalColorScheme"], TerminalColorScheme.paper.rawValue)
        XCTAssertEqual(defaults.bools["keepAliveEnabled"], true)
        XCTAssertEqual(defaults.stringArrays["extraKeyIDs"], ["control"])
        XCTAssertEqual(defaults.bools["defaultAllowClipboardWriting"], true)
    }

    func testOpenFontSizeSliderFollowsAChangeFromAnotherWindow() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The app-hosted test did not provide a window scene.")
        }
        let settings = AppSettings.shared
        let savedSize = settings.terminalFontSize
        defer { settings.terminalFontSize = savedSize }
        settings.terminalFontSize = 14
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: TerminalFontSizeControl())
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        func slider(in view: UIView) -> UISlider? {
            (view as? UISlider) ?? view.subviews.lazy.compactMap { slider(in: $0) }.first
        }
        /// Where the thumb stands, as a font size, whatever range the slider itself uses.
        func shownSize() -> Double? {
            guard let slider = slider(in: window), slider.maximumValue > slider.minimumValue else { return nil }
            let share = Double((slider.value - slider.minimumValue) / (slider.maximumValue - slider.minimumValue))
            return AppSettings.minFontSize + share * (AppSettings.maxFontSize - AppSettings.minFontSize)
        }
        func shows(_ size: Double) async throws -> Bool {
            for _ in 0 ..< 100 {
                if let shown = shownSize(), abs(shown - size) < 0.1 { return true }
                try await Task.sleep(for: .milliseconds(20))
            }
            return false
        }

        let showsFirstSize = try await shows(14)
        XCTAssertTrue(showsFirstSize, "no slider with the saved size")
        settings.terminalFontSize = 20
        let showsNewSize = try await shows(20)
        XCTAssertTrue(showsNewSize, "the slider kept \(String(describing: shownSize()))")

        settings.useAsDefaultFontSize(17.8)
        XCTAssertEqual(settings.terminalFontSize, 18, "the label and the preview would differ")
        let showsZoom = try await shows(18)
        XCTAssertTrue(showsZoom, "the slider kept \(String(describing: shownSize()))")
    }

    func testFractionalFontSizeOfAnEarlierVersionIsReadAsAWholeOne() {
        let defaults = RecordingDefaults()
        defaults.doubles["terminalFontSize"] = 17.8
        let store = AppSettingsDefaultsStore(defaults: defaults.adapter, environment: [:])
        XCTAssertEqual(store.load().terminalFontSize, 18)
    }

    func testStoredDefaultsWithoutAControlHaveNoEffect() {
        let defaults = RecordingDefaults()
        defaults.strings["defaultTerminalType"] = "vt100"
        defaults.bools["defaultForceLineMode"] = true
        defaults.bools["defaultAgentForwarding"] = true

        let resolved = TerminalRuntimeSettingsResolver.resolve(
            server: ServerSnapshot(server: ServerProfile(name: "Prod", hostname: "example.com", username: "deploy")),
            settings: AppSettingsDefaultsStore(defaults: defaults.adapter, environment: [:]).load(),
            keepAliveInterval: nil
        )

        XCTAssertEqual(resolved.terminalType, "xterm-256color")
        XCTAssertFalse(resolved.forceLineMode)
        XCTAssertFalse(resolved.agentForwarding)
    }

    func testRuntimeSettingsResolverUsesServerThenGlobalThenHardDefault() {
        var values = AppSettingsValues.defaults
        values.defaultAllowClipboardWriting = false

        let server = ServerProfile(name: "Prod", hostname: "example.com", username: "deploy")
        server.terminalTypeOverride = "xterm-direct"
        server.mouseReportingOverride = true

        let resolved = TerminalRuntimeSettingsResolver.resolve(
            server: ServerSnapshot(server: server),
            settings: values,
            keepAliveInterval: 45
        )

        XCTAssertEqual(resolved.terminalType, "xterm-direct")
        XCTAssertTrue(resolved.mouseReporting)
        XCTAssertFalse(resolved.allowClipboardWriting)
        XCTAssertEqual(resolved.keepAliveInterval, 45)

        server.allowClipboardWritingOverride = true
        XCTAssertTrue(TerminalRuntimeSettingsResolver.resolve(
            server: ServerSnapshot(server: server),
            settings: values,
            keepAliveInterval: nil
        ).allowClipboardWriting)

        let hard = TerminalRuntimeSettingsResolver.resolve(
            server: ServerSnapshot(server: ServerProfile(name: "Hard", hostname: "h", username: "u")),
            settings: nil,
            keepAliveInterval: nil
        )
        XCTAssertEqual(hard.terminalType, "xterm-256color")
        XCTAssertEqual(hard.textEncoding, .utf8)
        XCTAssertTrue(hard.allowClipboardWriting)
    }

    func testTerminalFontCatalogKeepsBuiltinsFirstAndDetectsKnownMonospaceFont() {
        let builtins = TerminalBuiltinFont.allCases.map(\.rawValue)
        let fonts = TerminalFontCatalog.availableFonts

        XCTAssertEqual(Array(fonts.prefix(builtins.count)), builtins)
        XCTAssertEqual(TerminalFontCatalog.fontDisplayName(for: builtins[0]), TerminalBuiltinFont.allCases[0].displayName)
        XCTAssertTrue(TerminalFontCatalog.isMonospacedFont(named: "Menlo"))
        XCTAssertFalse(TerminalFontCatalog.isMonospacedFont(named: "HelveticaNeue"))
    }

    func testWipePolicyDeletesModelsSecretsDefaultsAndResetsRuntimeState() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let secureStore = RecordingWipeSecureStore()
        let defaults = RecordingDefaults()
        var didClearBookmark = false
        var didClearUnlockCache = false
        var didClearSessionStore = false
        var didResetSettings = false
        var didResetAppLock = false
        var didDisableDemoMode = false
        var didRemoveLocalFiles = false

        context.insert(ServerProfile(name: "Prod", hostname: "prod.example", username: "root", passwordKeychainID: "server-password"))
        context.insert(KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "private-key", passphraseKeychainID: "key-passphrase"))
        context.insert(CertificateRecord(name: "Cert", certType: "user", publicKeyData: Data("cert".utf8)))
        context.insert(KnownHostRecord(hostname: "prod.example", port: 22, keyFingerprint: "SHA256:abc", keyType: "ssh-ed25519"))
        context.insert(Workplace(name: "Ops"))
        context.insert(Snippet(name: "List", command: "ls"))
        context.insert(TransferRecord(serverID: UUID().uuidString, kind: .download, localPath: "/tmp/report.txt", remotePath: "/report.txt", bytesTotal: 1))
        context.insert(SessionLogEntry(serverID: UUID(), hostname: "prod.example", title: "Prod", transcript: "$ ls"))
        try context.save()
        let modelTypes = TermexModelSchemas.syncedModelTypes + TermexModelSchemas.localModelTypes
        for type in modelTypes {
            XCTAssertEqual(try count(type, in: context), 1, "\(type) needs a record to prove the wipe")
        }

        defaults.bools["hasCompletedOnboarding"] = true
        defaults.bools[AppModeManager.demoModeDefaultsKey] = true
        defaults.bools[AppModeManager.legacyDemoModeDefaultsKey] = true

        let policy = AppDataWipePolicy(
            secureStore: secureStore.adapter,
            deleteAllSecureItems: { secureStore.didDeleteAll = true },
            defaults: defaults.adapter,
            bundleIdentifier: { "com.magrathean.TermexTests" },
            clearConfigBookmark: { didClearBookmark = true },
            clearKeyUnlockCache: { didClearUnlockCache = true },
            clearSessionStore: { didClearSessionStore = true },
            resetSettings: { didResetSettings = true },
            setAppLockEnabled: { enabled in didResetAppLock = !enabled },
            setDemoModeEnabled: { enabled in didDisableDemoMode = !enabled },
            stopTransfers: {},
            removeLocalFiles: {
                didRemoveLocalFiles = true
                return true
            }
        )

        let result = try await policy.wipeAllAppData(in: context)

        XCTAssertEqual(result.deletedRecordCount, modelTypes.count)
        XCTAssertEqual(result.deletedSecureIDCount, 3)
        XCTAssertEqual(Set(secureStore.deletedIDs), ["server-password", "private-key", "key-passphrase"])
        XCTAssertTrue(secureStore.didDeleteAll)
        for type in modelTypes {
            XCTAssertEqual(try count(type, in: context), 0, "\(type) survived the wipe")
        }
        XCTAssertTrue(defaults.didRemovePersistentDomain)
        XCTAssertEqual(defaults.bools["hasCompletedOnboarding"], false)
        XCTAssertEqual(defaults.bools[AppModeManager.demoModeDefaultsKey], false)
        XCTAssertEqual(defaults.bools[AppModeManager.legacyDemoModeDefaultsKey], false)
        XCTAssertTrue(didClearBookmark)
        XCTAssertTrue(didClearUnlockCache)
        XCTAssertTrue(didClearSessionStore)
        XCTAssertTrue(didResetSettings)
        XCTAssertTrue(didResetAppLock)
        XCTAssertTrue(didDisableDemoMode)
        XCTAssertTrue(didRemoveLocalFiles)
    }

    func testUIFixtureResetRemovesThePreviousLaunchSessionLog() async throws {
        let container = try makeContainer()
        let original = ModelContext(container)
        let entry = SessionLogEntry(
            serverID: UUID(), hostname: "fixture.example", title: "Previous launch", transcript: "fixture marker"
        )
        original.insert(entry)
        try original.save()

        let reopened = ModelContext(container)
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<SessionLogEntry>()).map(\.id), [entry.id])
        UITestBootstrap.resetFixtureModels(in: reopened)

        let nextLaunch = ModelContext(container)
        XCTAssertEqual(try nextLaunch.fetchCount(FetchDescriptor<SessionLogEntry>()), 0)
        let wipe = AppDataWipePolicy(
            secureStore: RecordingWipeSecureStore().adapter,
            deleteAllSecureItems: {},
            defaults: RecordingDefaults().adapter,
            bundleIdentifier: { nil },
            clearConfigBookmark: {},
            clearKeyUnlockCache: {},
            clearSessionStore: {},
            resetSettings: {},
            setAppLockEnabled: { _ in },
            setDemoModeEnabled: { _ in },
            stopTransfers: {},
            removeLocalFiles: { true }
        )
        let result = try await wipe.wipeAllAppData(in: nextLaunch)
        XCTAssertEqual(result.deletedSessionLogs, 0)
    }

    func testWipePolicyKeepsSecretsWhenTheSaveFails() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let secureStore = RecordingWipeSecureStore()
        context.insert(ServerProfile(name: "Prod", hostname: "prod.example", username: "root", passwordKeychainID: "server-password"))
        context.insert(KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "private-key", passphraseKeychainID: "key-passphrase"))
        try context.save()

        struct SaveFailure: Error {}
        let policy = AppDataWipePolicy(
            secureStore: secureStore.adapter,
            deleteAllSecureItems: { secureStore.didDeleteAll = true },
            defaults: RecordingDefaults().adapter,
            bundleIdentifier: { nil },
            clearConfigBookmark: {},
            clearKeyUnlockCache: {},
            clearSessionStore: {},
            resetSettings: {},
            setAppLockEnabled: { _ in },
            setDemoModeEnabled: { _ in },
            stopTransfers: {},
            removeLocalFiles: {
                XCTFail("Files go only after the records are gone")
                return true
            },
            save: { _ in throw SaveFailure() }
        )

        do {
            _ = try await policy.wipeAllAppData(in: context)
            XCTFail("Expected the failed save to surface")
        } catch is SaveFailure {}
        XCTAssertTrue(secureStore.deletedIDs.isEmpty)
        XCTAssertFalse(secureStore.didDeleteAll)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ServerProfile>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).count, 1)
    }

    func testWipePolicyChangesNothingWhileATransferCannotStop() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let secureStore = RecordingWipeSecureStore()
        var didDisableDemoMode = false
        context.insert(ServerProfile(name: "Prod", hostname: "prod.example", username: "root", passwordKeychainID: "server-password"))
        try context.save()

        let policy = AppDataWipePolicy(
            secureStore: secureStore.adapter,
            deleteAllSecureItems: { secureStore.didDeleteAll = true },
            defaults: RecordingDefaults().adapter,
            bundleIdentifier: { nil },
            clearConfigBookmark: {},
            clearKeyUnlockCache: {},
            clearSessionStore: {},
            resetSettings: {},
            setAppLockEnabled: { _ in },
            setDemoModeEnabled: { enabled in didDisableDemoMode = !enabled },
            stopTransfers: { throw AppDataWipeError.transferStillStopping },
            removeLocalFiles: { true }
        )

        do {
            _ = try await policy.wipeAllAppData(in: context)
            XCTFail("Expected the running transfer to stop the wipe")
        } catch AppDataWipeError.transferStillStopping {}
        XCTAssertFalse(didDisableDemoMode)
        XCTAssertFalse(secureStore.didDeleteAll)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ServerProfile>()).count, 1)
    }

    func testWipeStopsPausedTransfersAndDropsTheEngineLogin() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let serverID = UUID().uuidString
        let paused = TransferRecord(serverID: serverID, kind: .upload, localPath: "/tmp/paused.txt", remotePath: "/paused.txt", bytesTotal: 10)
        paused.state = .resumable
        let finished = TransferRecord(serverID: serverID, kind: .upload, localPath: "/tmp/done.txt", remotePath: "/done.txt", bytesTotal: 10)
        finished.state = .completedVerified
        context.insert(paused)
        context.insert(finished)
        try context.save()
        let registry = TransferEngineRegistry()
        let engine = registry.engine(
            forServerID: serverID,
            host: SSHHost(hostname: "prod.example", username: "root"),
            auth: .password("synthetic"),
            modelContext: context
        )
        XCTAssertEqual(engine.active.count, 1)
        XCTAssertEqual(engine.recent.count, 1)

        try await AppDataWipePolicy.stopTransfers(in: registry)

        XCTAssertEqual(paused.state, .cancelled)
        XCTAssertTrue(registry.engineList.isEmpty)
        XCTAssertTrue(engine.active.isEmpty)
        XCTAssertTrue(engine.recent.isEmpty)
        XCTAssertFalse(engine.isWorkerRunning)
        guard case .none = engine.auth else {
            return XCTFail("The engine still holds the login")
        }
    }

    func testWipeRemovesLocalCopiesButKeepsFinishedDownloads() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("wipe-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        func makeFile(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("synthetic".utf8).write(to: url)
            return url
        }
        let removed = try [
            "support/UploadStaging/server/upload/report.txt",
            "support/DownloadStaging/.termex-tmp-\(UUID().uuidString)",
            "support/RemoteEditorDrafts/server/draft.json",
            "support/SSHConfig/config",
            "support/default.store",
            "support/default.store-wal",
            "support/TermexServerArchives/backup.termexarchive",
            "caches/RemoteFileCache/server/listing.json",
            "caches/TermexExports/transcript.txt",
            "tmp/TermexExports/known_hosts",
            "earlier/.termex-tmp-\(UUID().uuidString)-report.txt",
            "earlier/.termex-tmp-\(UUID().uuidString)-folder.\(UUID().uuidString)/part.txt",
        ].map { try makeFile($0) }
        // Everything in the present downloads folder is the user's, whatever its name.
        let kept = try [
            "downloads/report.txt",
            "downloads/.termex-tmp-notes",
            "downloads/.termex-tmp-\(UUID().uuidString)-report.txt",
            "downloads/.termex-tmp-\(UUID().uuidString)-folder/report.txt",
            "earlier/report.txt",
            "earlier/.termex-tmp-notes",
            "earlier/.termex-tmp-folder/report.txt",
        ].map { try makeFile($0) }

        XCTAssertTrue(AppDataWipePolicy.removeLocalFiles(
            applicationSupport: root.appendingPathComponent("support"),
            caches: root.appendingPathComponent("caches"),
            temporary: root.appendingPathComponent("tmp"),
            downloads: [root.appendingPathComponent("downloads"), root.appendingPathComponent("earlier")]
        ))

        for url in removed {
            XCTAssertFalse(fileManager.fileExists(atPath: url.path), url.lastPathComponent)
        }
        for url in kept {
            XCTAssertTrue(fileManager.fileExists(atPath: url.path), url.path)
        }
    }

    func testDemoModeWaitsUntilNothingLiveCanEnd() {
        func blocker(sessions: Bool = false, transfers: Bool = false, syncing: Bool = false) -> String? {
            AppModeManager.demoModeBlocker(hasSessions: sessions, hasTransfers: transfers, isSyncing: syncing)
        }
        XCTAssertNil(blocker())
        XCTAssertNotNil(blocker(sessions: true))
        XCTAssertNotNil(blocker(transfers: true))
        XCTAssertNotNil(blocker(syncing: true))
    }

    private func count<T: PersistentModel>(_ type: T.Type, in context: ModelContext) throws -> Int {
        try context.fetchCount(FetchDescriptor<T>())
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = TermexModelSchemas.all
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }
}

private final class RecordingDefaults: @unchecked Sendable {
    var data: [String: Data] = [:]
    var strings: [String: String] = [:]
    var bools: [String: Bool] = [:]
    var doubles: [String: Double] = [:]
    var ints: [String: Int] = [:]
    var stringArrays: [String: [String]] = [:]
    var didRemovePersistentDomain = false

    var adapter: DefaultsAdapter {
        DefaultsAdapter(
            data: { [weak self] key in self?.data[key] },
            string: { [weak self] key in self?.strings[key] },
            bool: { [weak self] key in self?.bools[key] ?? false },
            double: { [weak self] key in self?.doubles[key] },
            int: { [weak self] key in self?.ints[key] },
            stringArray: { [weak self] key in self?.stringArrays[key] },
            objectExists: { [weak self] key in
                guard let self else { return false }
                return data[key] != nil
                    || strings[key] != nil
                    || bools[key] != nil
                    || doubles[key] != nil
                    || ints[key] != nil
                    || stringArrays[key] != nil
            },
            setData: { [weak self] value, key in self?.data[key] = value },
            setString: { [weak self] value, key in self?.strings[key] = value },
            setBool: { [weak self] value, key in self?.bools[key] = value },
            setDouble: { [weak self] value, key in self?.doubles[key] = value },
            setInt: { [weak self] value, key in self?.ints[key] = value },
            setStringArray: { [weak self] value, key in self?.stringArrays[key] = value },
            remove: { [weak self] key in
                self?.data.removeValue(forKey: key)
                self?.strings.removeValue(forKey: key)
                self?.bools.removeValue(forKey: key)
                self?.doubles.removeValue(forKey: key)
                self?.ints.removeValue(forKey: key)
                self?.stringArrays.removeValue(forKey: key)
            },
            removePersistentDomain: { [weak self] _ in
                self?.didRemovePersistentDomain = true
                self?.data.removeAll()
                self?.strings.removeAll()
                self?.bools.removeAll()
                self?.doubles.removeAll()
                self?.ints.removeAll()
                self?.stringArrays.removeAll()
            },
            synchronize: {}
        )
    }
}

private final class RecordingWipeSecureStore: @unchecked Sendable {
    var deletedIDs: [String] = []
    var didDeleteAll = false

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { _ in nil },
            presenceStatus: { _ in .present },
            save: { _, _ in },
            delete: { [weak self] id in self?.deletedIDs.append(id) }
        )
    }
}
