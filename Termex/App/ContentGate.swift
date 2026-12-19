import SwiftUI
import SwiftData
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
            case .background:
                appLock.applicationDidEnterBackground()
            case .active:
                appLock.applicationDidBecomeActive()
                runStartupMaintenance()
            case .inactive:
                break
            @unknown default:
                break
            }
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
            let result = try AppDataMaintenance.repairDanglingReferences(in: modelContext)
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
        let demoHostname = DemoServer.hostname
        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.hostname == demoHostname }
        )
        if let existing = try? modelContext.fetch(descriptor), !existing.isEmpty {
            return
        }

        let demoServer = ServerProfile(
            name: "Demo Server",
            hostname: DemoServer.hostname,
            port: 22,
            username: DemoServer.username,
            isFavorite: true
        )
        demoServer.portForwards = [
            PortForwardConfig(
                type: .local,
                bindAddress: "127.0.0.1",
                bindPort: 8080,
                targetAddress: "localhost",
                targetPort: 3000
            )
        ]
        modelContext.insert(demoServer)

        let stagingServer = ServerProfile(
            name: "Staging (via Demo Server)",
            hostname: "staging.demo.termex.app",
            port: 22,
            username: DemoServer.username,
            jumpHostID: demoServer.id,
            usePersistentTmux: true
        )
        modelContext.insert(stagingServer)

        let demoWorkplace = Workplace(name: "Demo Workspace")
        demoWorkplace.serverIDs = [demoServer.id, stagingServer.id]
        modelContext.insert(demoWorkplace)

        let snippets = [
            ("System info", "uname -a && uptime"),
            ("Disk usage", "df -h"),
            ("Tail app log", "tail -n 20 logs/app.log"),
            ("Deploy", "./scripts/deploy.sh {{target}}"),
        ]
        for (index, snippet) in snippets.enumerated() {
            modelContext.insert(Snippet(name: snippet.0, command: snippet.1, sortOrder: index))
        }

        do {
            try modelContext.save()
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
