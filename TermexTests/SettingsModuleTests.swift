import SwiftData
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
        defaults.strings["defaultTerminalType"] = "vt100"
        defaults.strings["defaultTerminalTextEncoding"] = TerminalTextEncoding.isoLatin1.rawValue
        defaults.bools["defaultDeleteSendsBackspace"] = true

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
        XCTAssertEqual(values.defaultTerminalType, "vt100")
        XCTAssertEqual(values.defaultTerminalTextEncoding, .isoLatin1)
        XCTAssertTrue(values.defaultDeleteSendsBackspace)

        store.saveTerminalFontSize(20)
        store.saveTerminalFontName("Menlo")
        store.saveTerminalColorScheme(.paper)
        store.saveKeepAliveEnabled(true)
        store.saveExtraKeyIDs(["control"])
        store.saveDefaultTerminalType("ansi")
        store.saveDefaultTerminalTextEncoding(.utf8)
        store.saveDefaultDeleteSendsBackspace(false)

        XCTAssertEqual(defaults.doubles["terminalFontSize"], 20)
        XCTAssertEqual(defaults.strings["terminalFontName"], "Menlo")
        XCTAssertEqual(defaults.strings["terminalColorScheme"], TerminalColorScheme.paper.rawValue)
        XCTAssertEqual(defaults.bools["keepAliveEnabled"], true)
        XCTAssertEqual(defaults.stringArrays["extraKeyIDs"], ["control"])
        XCTAssertEqual(defaults.strings["defaultTerminalType"], "ansi")
        XCTAssertEqual(defaults.strings["defaultTerminalTextEncoding"], TerminalTextEncoding.utf8.rawValue)
        XCTAssertEqual(defaults.bools["defaultDeleteSendsBackspace"], false)
    }

    func testRuntimeSettingsResolverUsesServerThenGlobalThenHardDefault() {
        var values = AppSettingsValues.defaults
        values.defaultTerminalType = "vt100"
        values.defaultTerminalTextEncoding = .isoLatin1
        values.defaultMouseReporting = false
        values.defaultDeleteSendsBackspace = true

        let server = ServerProfile(name: "Prod", hostname: "example.com", username: "deploy")
        server.terminalTypeOverride = "xterm-direct"
        server.mouseReportingOverride = true

        let resolved = TerminalRuntimeSettingsResolver.resolve(
            server: ServerSnapshot(server: server),
            settings: values,
            keepAliveInterval: 45
        )

        XCTAssertEqual(resolved.terminalType, "xterm-direct")
        XCTAssertEqual(resolved.textEncoding, .isoLatin1)
        XCTAssertTrue(resolved.mouseReporting)
        XCTAssertTrue(resolved.deleteSendsBackspace)
        XCTAssertEqual(resolved.keepAliveInterval, 45)

        let hard = TerminalRuntimeSettingsResolver.resolve(
            server: ServerSnapshot(server: ServerProfile(name: "Hard", hostname: "h", username: "u")),
            settings: nil,
            keepAliveInterval: nil
        )
        XCTAssertEqual(hard.terminalType, "xterm-256color")
        XCTAssertEqual(hard.textEncoding, .utf8)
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

        context.insert(ServerProfile(name: "Prod", hostname: "prod.example", username: "root", passwordKeychainID: "server-password"))
        context.insert(KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "private-key", passphraseKeychainID: "key-passphrase"))
        context.insert(CertificateRecord(name: "Cert", certType: "user", publicKeyData: Data("cert".utf8)))
        context.insert(KnownHostRecord(hostname: "prod.example", port: 22, keyFingerprint: "SHA256:abc", keyType: "ssh-ed25519"))
        context.insert(Workplace(name: "Ops"))
        context.insert(Snippet(name: "List", command: "ls"))
        try context.save()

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
        )

        let result = try await policy.wipeAllAppData(in: context)

        XCTAssertEqual(result.deletedRecordCount, 6)
        XCTAssertEqual(result.deletedSecureIDCount, 3)
        XCTAssertEqual(Set(secureStore.deletedIDs), ["server-password", "private-key", "key-passphrase"])
        XCTAssertTrue(secureStore.didDeleteAll)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ServerProfile>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CertificateRecord>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KnownHostRecord>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Workplace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Snippet>()).count, 0)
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

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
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
            saveSensitive: { _, _ in },
            delete: { [weak self] id in self?.deletedIDs.append(id) }
        )
    }
}
