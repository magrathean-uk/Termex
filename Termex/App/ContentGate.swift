import SwiftUI
import SwiftData
import UIKit
import os

/// Root-level shell for onboarding, demo mode and the main app.
struct ContentGate: View {
    @Environment(AppModeManager.self) private var appModeManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Bindable private var appLock = AppLockCoordinator.shared
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("missingLocalSecretsCount") private var missingLocalSecretsCount = 0
    @AppStorage("missingLocalSecretsSummary") private var missingLocalSecretsSummary = ""
    @State private var pendingOnboardingServer: OnboardingServerDraft?
    @State private var onboardingTerminalServerID: UUID?
    @State private var onboardingSaveError: String?
    @State private var lastStartupMaintenanceSignature = ""
    @State private var startupMaintenanceAlert: StartupMaintenanceAlert?

    var body: some View {
        Group {
            if !hasCompletedOnboarding {
                OnboardingView(
                    onComplete: { draft in
                        pendingOnboardingServer = draft
                        finishOnboarding()
                    },
                    onDemoMode: {
                        // Go straight to the seeded demo servers; reviewers
                        // should not have to find a second step.
                        enterDemoMode()
                    }
                )
            } else {
                RootView(
                    autoOpenServerID: onboardingTerminalServerID,
                    onAutoOpenConsumed: {
                        onboardingTerminalServerID = nil
                    }
                )
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .trailing)),
                        removal: .opacity
                    )
                )
            }
        }
        .background {
            AppLockWindowShield(
                isPresented: appLock.isEnabled && (appLock.isLocked || scenePhase != .active),
                blocksInput: appLock.isLocked && scenePhase == .active
            )
        }
        .background {
            OverwritePromptPresenter(registry: .shared)
        }
        .animation(TermexDesign.Motion.emphasis, value: hasCompletedOnboarding)
        .background {
            KnownHostsPromptPresenter(coordinator: .shared)
        }
        .alert(item: $startupMaintenanceAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .alert(
            "Couldn't Save Server",
            isPresented: Binding(
                get: { onboardingSaveError != nil },
                set: { if !$0 { onboardingSaveError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(onboardingSaveError ?? "Try saving the server again.")
        }
        .onChange(of: appModeManager.isDemoMode) { _, isDemoMode in
            if isDemoMode {
                seedDemoData()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                appLock.applicationDidBecomeActive()
                runStartupMaintenance()
            case .inactive, .background:
                break
            @unknown default:
                break
            }
        }
        // Posted once the last window has left the foreground. The scene phase is this window's own,
        // and the lock covers every window, so closing one must not lock the others.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            appLock.applicationDidEnterBackground()
        }
        .onAppear {
            if scenePhase == .active {
                appLock.applicationDidBecomeActive()
            }
            runStartupMaintenance()
            if appModeManager.isDemoMode {
                seedDemoData()
            }
        }
    }

    private func runStartupMaintenance() {
        do {
            let result = try StartupMaintenance.run(in: modelContext)
            missingLocalSecretsCount = result.missingLocalSecrets.count
            missingLocalSecretsSummary = result.missingLocalSecretsSummary

            let signature = result.missingLocalSecrets.map(\.id).sorted().joined(separator: "|")
            if result.hasMissingLocalSecrets {
                if signature != lastStartupMaintenanceSignature {
                    startupMaintenanceAlert = StartupMaintenanceAlert(
                        title: "Credentials Need Attention",
                        message: result.missingLocalSecretsMessage()
                    )
                    Log.diagnosticsError(
                        "Found device-local secret gaps at startup: \(result.missingLocalSecretsSummary)"
                    )
                }
                lastStartupMaintenanceSignature = signature
            } else {
                lastStartupMaintenanceSignature = ""
            }
        } catch {
            Log.general.error("Failed to repair app data at launch: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func seedDemoData() {
        DemoServer.prepareSandbox()
        do {
            try DemoSamples.seed(in: modelContext)
        } catch {
            Log.general.error("Failed to save demo data: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func finishOnboarding() {
        let serverID = createPendingOnboardingServerIfNeeded()
        switch OnboardingCompletionPolicy.outcome(
            savedServerID: serverID,
            hasPendingDraft: pendingOnboardingServer != nil
        ) {
        case .stayOnboarding:
            onboardingSaveError = "Your server details are still here. Try saving again."
        case .enterRoot(let serverID):
            onboardingTerminalServerID = serverID
            hasCompletedOnboarding = true
        }
    }

    private func enterDemoMode() {
        hasCompletedOnboarding = true
        pendingOnboardingServer = nil
        onboardingTerminalServerID = nil
        appModeManager.isDemoMode = true
        seedDemoData()
    }

    private func createPendingOnboardingServerIfNeeded() -> UUID? {
        guard let draft = pendingOnboardingServer else { return nil }

        do {
            let serverID = try ServerProfileWriter.save(
                draft,
                mode: .insert,
                context: modelContext
            )
            pendingOnboardingServer = nil
            Log.sessionDebug("onboarding createPendingOnboardingServerIfNeeded created server id=\(serverID.uuidString)")
            return serverID
        } catch {
            Log.general.error("Failed to save onboarding server: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }
}

@MainActor
enum StartupMaintenance {
    /// The repair, or only its check for missing secrets while the repair has to wait. The check
    /// changes no record, and the end of a transfer does not start the repair.
    static func run(
        in context: ModelContext,
        transfers: TransferEngineRegistry = .shared,
        secureStore: SecureStoreAdapter = .live
    ) throws -> AppDataMaintenanceResult {
        if let result = try repair(in: context, transfers: transfers, secureStore: secureStore) {
            return result
        }
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        var result = AppDataMaintenanceResult()
        result.missingLocalSecrets = SecretInventory.catalog(servers: servers, keys: keys)
            .missingLocalSecretReferences(secureStore: secureStore)
        return result
    }

    /// The repair also marks every running transfer record as failed. That is right for one left
    /// over from an earlier launch, but not while an engine runs it, so the repair then waits for
    /// the next activation and returns nil.
    static func repair(
        in context: ModelContext,
        transfers: TransferEngineRegistry = .shared,
        secureStore: SecureStoreAdapter = .live
    ) throws -> AppDataMaintenanceResult? {
        guard transfers.runningTransfers.isEmpty else { return nil }
        return try AppDataMaintenance.repairDanglingReferences(in: context, secureStore: secureStore)
    }
}

private struct StartupMaintenanceAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

enum OnboardingCompletionPolicy {
    enum Outcome: Equatable {
        case stayOnboarding
        case enterRoot(serverID: UUID?)
    }

    static func outcome(savedServerID: UUID?, hasPendingDraft: Bool) -> Outcome {
        if let savedServerID {
            return .enterRoot(serverID: savedServerID)
        }
        return hasPendingDraft ? .stayOnboarding : .enterRoot(serverID: nil)
    }
}

#Preview("Onboarding") {
    ContentGate()
        .environment(AppModeManager.shared)
}
