import Foundation
import SwiftData
import TerminalKit
import UIKit

enum UITestBootstrap {
    private static let enabledArgument = "-TERMEX_UI_TESTING"
    private static let resetArgument = "-TERMEX_UI_TEST_RESET"
    private static let directImportArgument = "-TERMEX_UI_TEST_DIRECT_IMPORT"
    private static let skipLocalNetworkPromptArgument = "-TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT"
    private static let demoRootArgument = "-TERMEX_UI_TEST_DEMO_ROOT"

    struct IdentityFixture {
        let name: String
        let text: String
    }

    static var isEnabled: Bool {
        isExplicitUITestProcess || isHostedXCTest || isLaunchedByTestManager
    }

    static var shouldResetPersistentState: Bool {
        hasArgument(resetArgument)
            || hasEnvironmentFlag("TERMEX_UI_TEST_RESET")
            || isHostedXCTest
            || (isLaunchedByTestManager && !isExplicitUITestProcess)
    }

    static var shouldUseDirectIdentityImport: Bool {
        hasArgument(directImportArgument) || hasEnvironmentFlag("TERMEX_UI_TEST_DIRECT_IMPORT")
    }

    static var shouldSkipLocalNetworkPrompt: Bool {
        hasArgument(skipLocalNetworkPromptArgument) || hasEnvironmentFlag("TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT")
    }

    static var shouldStartDemoRoot: Bool {
        hasArgument(demoRootArgument) || hasEnvironmentFlag("TERMEX_UI_TEST_DEMO_ROOT")
    }

    static var autoOpenJumpHostSetup: Bool {
        hasEnvironmentFlag("TERMEX_UI_TEST_AUTO_JUMP")
    }

    static var usesFastSSHProbeFailure: Bool {
        hasArgument("-TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE")
            || hasEnvironmentFlag("TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE")
    }

    /// Set while pictures for the store are taken, which must show the app as users see it.
    static var isCapturingScreenshots: Bool {
        hasArgument("-TERMEX_UI_TEST_CAPTURE")
    }

    static var usesFakeSharedServers: Bool {
        hasArgument("-TERMEX_UI_TEST_FAKE_SHARED_SERVERS")
    }

    static var seedsTransfers: Bool {
        hasArgument("-TERMEX_UI_TEST_SEED_TRANSFERS") || hasEnvironmentFlag("TERMEX_UI_TEST_SEED_TRANSFERS")
    }

    static var keyFixture: IdentityFixture? {
        fixture(nameKey: "TERMEX_UI_TEST_KEY_NAME", textKey: "TERMEX_UI_TEST_KEY_TEXT")
    }

    static var certificateFixture: IdentityFixture? {
        fixture(nameKey: "TERMEX_UI_TEST_CERT_NAME", textKey: "TERMEX_UI_TEST_CERT_TEXT")
    }

    @MainActor
    static func prepareProcess() {
        guard isEnabled else { return }

        UIView.setAnimationsEnabled(false)

        let defaults = UserDefaults.standard
        if shouldResetPersistentState {
            defaults.set(false, forKey: "hasCompletedOnboarding")
            defaults.set(SyncMode.localOnly.rawValue, forKey: SyncMode.defaultsKey)
            defaults.removeObject(forKey: "missingLocalSecretsCount")
            defaults.removeObject(forKey: "missingLocalSecretsSummary")
            defaults.removeObject(forKey: "termex.lastRootRoute")
            defaults.removeObject(forKey: AppModeManager.demoModeDefaultsKey)
            defaults.removeObject(forKey: AppModeManager.legacyDemoModeDefaultsKey)
            defaults.removeObject(forKey: TerminalRenderingBackend.userDefaultsKey)
        }

        if shouldStartDemoRoot {
            defaults.set(true, forKey: "hasCompletedOnboarding")
            defaults.set(true, forKey: AppModeManager.demoModeDefaultsKey)
            defaults.set(true, forKey: AppModeManager.legacyDemoModeDefaultsKey)
        }
    }

    @MainActor
    static func resetPersistentStateIfNeeded(using container: ModelContainer) {
        guard isEnabled, shouldResetPersistentState else { return }

        resetFixtureModels(in: container.mainContext)

        LocalSecureStore.deleteAll()
        RootRoutePersistence.clear()
        // The system keeps the identity of a window across launches, and with it the terminal it showed.
        RootRoutePersistence.clearEveryScene()
        SessionResumeStore.clear()
        KeyUnlockCache.shared.clearAll()
        DiagnosticsLogStore.shared.clearAll()

        // Downloads outlive launches; a leftover copy would turn a test's
        // first download into an overwrite prompt.
        let fileManager = FileManager.default
        for downloads in TransferEngine.defaultDownloadRoots {
            let items = (try? fileManager.contentsOfDirectory(at: downloads, includingPropertiesForKeys: nil)) ?? []
            items.forEach { try? fileManager.removeItem(at: $0) }
        }

        // The demo server keeps its files across launches. A test that deletes one
        // would otherwise leave the next test with an empty backups folder.
        let demoServer = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TermexDemoServer", isDirectory: true)
        if let demoServer {
            try? fileManager.removeItem(at: demoServer)
        }
    }

    @MainActor
    static func resetFixtureModels(in context: ModelContext) {
        deleteAll(ServerProfile.self, in: context)
        deleteAll(KeyRecord.self, in: context)
        deleteAll(CertificateRecord.self, in: context)
        deleteAll(KnownHostRecord.self, in: context)
        deleteAll(Workplace.self, in: context)
        deleteAll(Snippet.self, in: context)
        deleteAll(TransferRecord.self, in: context)
        deleteAll(SessionLogEntry.self, in: context)
        try? context.save()
    }

    private static func fixture(nameKey: String, textKey: String) -> IdentityFixture? {
        #if !DEBUG
        return nil
        #else
        guard isEnabled, shouldUseDirectIdentityImport else { return nil }

        let environment = ProcessInfo.processInfo.environment
        guard
            let text = environment[textKey],
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }

        let name = environment[nameKey]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return IdentityFixture(
            name: (name?.isEmpty == false ? name : nil) ?? "ImportedIdentity",
            text: text
        )
        #endif
    }

    private static func deleteAll<T: PersistentModel>(_ type: T.Type, in context: ModelContext) {
        let descriptor = FetchDescriptor<T>()
        guard let items = try? context.fetch(descriptor) else { return }
        for item in items {
            context.delete(item)
        }
    }

    // Release builds never honour UI-test launch arguments or environment.
    // A hook reads through these helpers or stands in a DEBUG block itself.
    private static func hasArgument(_ argument: String) -> Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains(argument)
        #else
        false
        #endif
    }

    private static func hasEnvironmentFlag(_ key: String) -> Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment[key] == "1"
        #else
        false
        #endif
    }

    private static var isHostedXCTest: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }

    private static var isLaunchedByTestManager: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["TESTMANAGERD_SIM_SOCK"] != nil
        #else
        false
        #endif
    }

    private static var isExplicitUITestProcess: Bool {
        hasArgument(enabledArgument) || hasEnvironmentFlag("TERMEX_UI_TESTING")
    }
}
