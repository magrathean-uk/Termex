import SwiftUI
import SwiftData
import os

/// Root-level view that gates app access behind subscription
struct ContentGate: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("missingLocalSecretsCount") private var missingLocalSecretsCount = 0
    @AppStorage("missingLocalSecretsSummary") private var missingLocalSecretsSummary = ""
    @State private var showPaywall = false
    @State private var pendingOnboardingServer: OnboardingServerDraft?
    @State private var onboardingTerminalServerID: UUID?
    @State private var lastStartupMaintenanceSignature = ""
    @State private var startupMaintenanceAlert: StartupMaintenanceAlert?

    var body: some View {
        Group {
            if !hasCompletedOnboarding {
                OnboardingView(
                    onComplete: { draft in
                        pendingOnboardingServer = draft
                        if subscriptionManager.hasAccess {
                            finishOnboarding()
                        } else {
                            showPaywall = true
                        }
                    },
                    onDemoMode: {
                        enableDemoModeForOnboarding()
                    }
                )
                .sheet(isPresented: $showPaywall) {
                    PaywallView(
                        onSubscribed: {
                            finishOnboarding()
                            showPaywall = false
                        },
                        onDemoMode: {
                            enterDemoMode()
                        }
                    )
                    .environment(subscriptionManager)
                    .interactiveDismissDisabled(true)
                }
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
                .fullScreenCover(isPresented: $showPaywall) {
                    PaywallView(
                        onSubscribed: { showPaywall = false },
                        onDemoMode: { enterDemoMode() }
                    )
                    .environment(subscriptionManager)
                    .interactiveDismissDisabled(true)
                }
            }
        }
        .animation(TermexDesign.Motion.emphasis, value: hasCompletedOnboarding)
        .animation(TermexDesign.Motion.standard, value: subscriptionManager.hasAccess)
        .overlay(KnownHostsPromptPresenter(coordinator: .shared))
        .alert(item: $startupMaintenanceAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .onChange(of: subscriptionManager.hasAccess) { _, hasAccess in
            if !hasAccess {
                showPaywall = true
            } else {
                showPaywall = false
            }
        }
        .onChange(of: subscriptionManager.isDemoMode) { _, isDemoMode in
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
            runStartupMaintenance()
            if subscriptionManager.isDemoMode {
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
        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.hostname == "demo.termex.app" }
        )
        if let existing = try? modelContext.fetch(descriptor), !existing.isEmpty {
            return
        }

        let demoServer = ServerProfile(
            name: "Demo Server",
            hostname: "demo.termex.app",
            port: 22,
            username: "demo_user"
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

        let demoWorkplace = Workplace(name: "Demo Workspace")
        demoWorkplace.serverIDs = [demoServer.id]
        modelContext.insert(demoWorkplace)

        let demoSnippet = Snippet(
            name: "Status",
            command: "status"
        )
        modelContext.insert(demoSnippet)

        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to save demo data: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func finishOnboarding() {
        onboardingTerminalServerID = createPendingOnboardingServerIfNeeded()
        hasCompletedOnboarding = true
    }

    private func enableDemoModeForOnboarding() {
        subscriptionManager.isDemoMode = true
        seedDemoData()
        showPaywall = false
    }

    private func enterDemoMode() {
        showPaywall = false
        hasCompletedOnboarding = true
        pendingOnboardingServer = nil
        onboardingTerminalServerID = nil
        subscriptionManager.isDemoMode = true
        seedDemoData()
    }

    private func createPendingOnboardingServerIfNeeded() -> UUID? {
        guard let draft = pendingOnboardingServer else { return nil }
        defer { pendingOnboardingServer = nil }

        do {
            let serverID = try ServerProfileWriter.save(
                draft,
                mode: .insert,
                context: modelContext
            )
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

#Preview("Onboarding") {
    ContentGate()
        .environment(SubscriptionManager.shared)
}
