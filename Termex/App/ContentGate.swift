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
    /// The gaps that an alert has already named, kept across launches: on a device that syncs, a
    /// missing password or key is normal, and only a new gap is worth another alert.
    @AppStorage("reportedMissingLocalSecrets") private var reportedMissingLocalSecrets = ""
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

            let report = MissingLocalSecretsReport(
                current: result.missingLocalSecrets,
                reported: reportedMissingLocalSecrets
            )
            if !report.newGaps.isEmpty {
                var newResult = result
                newResult.missingLocalSecrets = report.newGaps
                startupMaintenanceAlert = StartupMaintenanceAlert(
                    title: "Credentials Need Attention",
                    message: newResult.missingLocalSecretsMessage()
                )
                Log.diagnosticsError(
                    "Found device-local secret gaps at startup: \(result.missingLocalSecretsSummary)"
                )
            }
            if reportedMissingLocalSecrets != report.reported {
                reportedMissingLocalSecrets = report.reported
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
        var serverID: UUID?
        do {
            serverID = try createPendingOnboardingServerIfNeeded()
        } catch {
            onboardingSaveError = OnboardingCompletionPolicy.saveErrorMessage(for: error)
        }
        switch OnboardingCompletionPolicy.outcome(
            savedServerID: serverID,
            hasPendingDraft: pendingOnboardingServer != nil
        ) {
        case .stayOnboarding:
            // The alert above says why; the form keeps what was typed.
            break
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

    private func createPendingOnboardingServerIfNeeded() throws -> UUID? {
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
            throw error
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

/// Which missing passwords, keys and passphrases still have to be reported.
struct MissingLocalSecretsReport {
    let newGaps: [MissingLocalSecretReference]
    /// What to remember. A gap that was closed drops out, so losing the secret again is reported.
    let reported: String

    init(current: [MissingLocalSecretReference], reported: String) {
        let known = Set(reported.components(separatedBy: "|"))
        newGaps = current.filter { !known.contains($0.id) }
        self.reported = current.map(\.id).sorted().joined(separator: "|")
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

    static func saveErrorMessage(for error: any Error) -> String {
        "\(error.localizedDescription)\n\nYour server details are still here. Change what is needed and try saving again."
    }
}

#Preview("Onboarding") {
    ContentGate()
        .environment(AppModeManager.shared)
}
