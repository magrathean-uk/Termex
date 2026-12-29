import SwiftUI
import SwiftData
import os

/// Root-level shell for onboarding, demo mode and the main app.
struct ContentGate: View {
    @Environment(AppModeManager.self) private var appModeManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("missingLocalSecretsCount") private var missingLocalSecretsCount = 0
    @AppStorage("missingLocalSecretsSummary") private var missingLocalSecretsSummary = ""
    @State private var pendingOnboardingServer: OnboardingServerDraft?
    @State private var onboardingTerminalServerID: UUID?
    @State private var onboardingSaveError: String?
    @State private var demoModeBlocker: String?
    /// The gaps that an alert has already named, kept across launches: on a device that syncs, a
    /// missing password or key is normal, and only a new gap is worth another alert.
    @AppStorage("reportedMissingLocalSecrets") private var reportedMissingLocalSecrets = ""
    @State private var startupMaintenanceAlert: StartupMaintenanceAlert?
    private var wipeNotice = AppDataWipeNotice.shared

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
        .modifier(AppLockProtection())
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
        .alert(
            "Reset Complete",
            isPresented: Binding(
                get: { wipeNotice.message != nil },
                set: { if !$0 { wipeNotice.message = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(wipeNotice.message ?? "App data was reset.")
        }
        .alert(
            "Demo Mode Cannot Start",
            isPresented: Binding(
                get: { demoModeBlocker != nil },
                set: { if !$0 { demoModeBlocker = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(demoModeBlocker ?? "")
        }
        .onChange(of: appModeManager.isDemoMode) { _, isDemoMode in
            if isDemoMode {
                seedDemoData()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                runStartupMaintenance()
            }
        }
        .onAppear {
            // It asks the Keychain for every secret. A launch that is not active yet runs it on activation.
            if scenePhase == .active {
                runStartupMaintenance()
            }
            if appModeManager.isDemoMode {
                seedDemoData()
            }
        }
    }

    private func runStartupMaintenance() {
        // Here as well as in RootView, which is not on screen after a wipe.
        try? AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(modelContext.container))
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
        do {
            try DemoSandbox.app.prepare()
        } catch {
            // The terminal and Files try again and show the reason.
            Log.general.error("Failed to prepare the demo files: \(error.localizedDescription, privacy: .private)")
        }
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
        // No session or transfer exists before the first screen has been passed.
        if let reason = AppModeManager.demoModeBlocker(
            hasSessions: false,
            hasTransfers: false,
            isSyncing: TermexModelContainerFactory.launchSyncMode == .appleCloud
        ) {
            demoModeBlocker = reason
            return
        }
        hasCompletedOnboarding = true
        pendingOnboardingServer = nil
        onboardingTerminalServerID = nil
        appModeManager.isDemoMode = true
        seedDemoData()
    }

    private func createPendingOnboardingServerIfNeeded() throws -> UUID? {
        guard let draft = pendingOnboardingServer else { return nil }

        do {
            let serverID = try OnboardingCompletionPolicy.save(draft, context: modelContext)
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
    /// Repairs the stored records and reports missing secrets. A record that an engine runs right
    /// now is left alone; everything else is repaired also while a transfer runs.
    static func run(
        in context: ModelContext,
        transfers: TransferEngineRegistry = .shared,
        secureStore: SecureStoreAdapter = .live,
        policy: DanglingReferencePolicy = .live,
        uploadStagingRoot: URL = TransferEngine.defaultUploadStagingRoot,
        draftStore: RemoteEditorDraftStore = .live
    ) throws -> AppDataMaintenanceResult {
        try AppDataMaintenance.repairDanglingReferences(
            in: context,
            secureStore: secureStore,
            policy: policy,
            protectedUploadPaths: { transfers.protectedUploadPaths },
            liveTransferIDs: { Set(transfers.runningTransfers.map(\.id)) },
            uploadStagingRoot: uploadStagingRoot,
            draftStore: draftStore
        )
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

    @MainActor
    static func save(
        _ draft: OnboardingServerDraft,
        context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        defaults: UserDefaults = .standard,
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> UUID {
        let serverID = try ServerProfileWriter.save(
            draft, mode: .insert, context: context, secureStore: secureStore, commit: commit
        )
        // One that was removed in the setup must not come back from the SSH config.
        ForwardingCoordinator.noteForwardsTakenOver(draft.configForwards, serverID: serverID, defaults: defaults)
        return serverID
    }

    static func saveErrorMessage(for error: any Error) -> String {
        "\(error.localizedDescription)\n\nYour server details are still here. Change what is needed and try saving again."
    }
}

#Preview("Onboarding") {
    ContentGate()
        .environment(AppModeManager.shared)
}
