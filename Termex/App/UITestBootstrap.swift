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
        ProcessInfo.processInfo.arguments.contains(enabledArgument)
    }

    static var shouldResetPersistentState: Bool {
        ProcessInfo.processInfo.arguments.contains(resetArgument)
    }

    static var shouldUseDirectIdentityImport: Bool {
        ProcessInfo.processInfo.arguments.contains(directImportArgument)
    }

    static var shouldSkipLocalNetworkPrompt: Bool {
        ProcessInfo.processInfo.arguments.contains(skipLocalNetworkPromptArgument)
    }

    static var shouldStartDemoRoot: Bool {
        ProcessInfo.processInfo.arguments.contains(demoRootArgument)
    }

    static var autoOpenJumpHostSetup: Bool {
        ProcessInfo.processInfo.environment["TERMEX_UI_TEST_AUTO_JUMP"] == "1"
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
            defaults.removeObject(forKey: SubscriptionManager.demoModeDefaultsKey)
            defaults.removeObject(forKey: SubscriptionManager.legacyDemoModeDefaultsKey)
            defaults.removeObject(forKey: "com.magrathean.TermexApp.subscriptionStatus")
            defaults.removeObject(forKey: "com.magrathean.Termex.subscriptionStatus")
            defaults.removeObject(forKey: TerminalRenderingBackend.userDefaultsKey)
        }

        if shouldStartDemoRoot {
            defaults.set(true, forKey: "hasCompletedOnboarding")
            defaults.set(true, forKey: SubscriptionManager.demoModeDefaultsKey)
            defaults.set(true, forKey: SubscriptionManager.legacyDemoModeDefaultsKey)
        }
    }

    @MainActor
    static func resetPersistentStateIfNeeded(using container: ModelContainer) {
        guard isEnabled, shouldResetPersistentState else { return }

        let context = container.mainContext

        deleteAll(ServerProfile.self, in: context)
        deleteAll(KeyRecord.self, in: context)
        deleteAll(CertificateRecord.self, in: context)
        deleteAll(KnownHostRecord.self, in: context)
        deleteAll(Workplace.self, in: context)
        deleteAll(Snippet.self, in: context)
        deleteAll(TransferRecord.self, in: context)

        try? context.save()

        LocalSecureStore.deleteAll()
        RootRoutePersistence.clear()
        SessionResumeStore.clear()
        KeyUnlockCache.shared.clearAll()
        DiagnosticsLogStore.shared.clearAll()
    }

    private static func fixture(nameKey: String, textKey: String) -> IdentityFixture? {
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
    }

    private static func deleteAll<T: PersistentModel>(_ type: T.Type, in context: ModelContext) {
        let descriptor = FetchDescriptor<T>()
        guard let items = try? context.fetch(descriptor) else { return }
        for item in items {
            context.delete(item)
        }
    }
}
