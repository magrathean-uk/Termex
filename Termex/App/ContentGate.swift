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
                // First launch: show onboarding → paywall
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
                RootView(autoOpenServerID: onboardingTerminalServerID)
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
        .animation(.easeInOut, value: subscriptionManager.hasAccess)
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

        let hostname = draft.hostname
        let port = draft.port
        let username = draft.username

        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate {
                $0.hostname == hostname && $0.port == port && $0.username == username
            }
        )

        if let existing = try? modelContext.fetch(descriptor), !existing.isEmpty {
            Log.sessionDebug(
                "onboarding createPendingOnboardingServerIfNeeded reusing existing server id=\(existing[0].id.uuidString) name=\(existing[0].displayName)"
            )
            return existing[0].id
        }

        let passwordKeychainID: String?
        do {
            passwordKeychainID = try storePasswordIfNeeded(
                password: draft.password,
                authMode: draft.authMode,
                logContext: "onboarding password"
            )
        } catch {
            Log.general.error("Failed to persist onboarding password: \(error.localizedDescription, privacy: .private)")
            return nil
        }

        var resolvedJumpHostID = draft.jumpHostID
        if let customJump = draft.customJumpHost {
            resolvedJumpHostID = resolveOrCreateCustomJumpHost(customJump)
            if resolvedJumpHostID == nil {
                return nil
            }
        }

        let profile = ServerProfile(
            name: draft.name,
            hostname: hostname,
            port: port,
            username: username,
            passwordKeychainID: passwordKeychainID,
            authModeRaw: draft.authMode.rawValue,
            preferredKeyIDsData: try? JSONEncoder().encode(draft.preferredKeyIDs),
            preferredCertificateIDsData: try? JSONEncoder().encode(draft.preferredCertificateIDs),
            identitiesOnly: draft.identitiesOnly,
            portForwardsData: try? JSONEncoder().encode(draft.portForwards),
            jumpHostID: resolvedJumpHostID,
            usePersistentTmux: draft.usePersistentTmux,
            tmuxWorkingDirectory: draft.tmuxWorkingDirectory,
            startupCommand: draft.startupCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : draft.startupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        modelContext.insert(profile)

        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to save onboarding server: \(error.localizedDescription, privacy: .private)")
            return nil
        }

        Log.sessionDebug(
            "onboarding createPendingOnboardingServerIfNeeded created server id=\(profile.id.uuidString) name=\(profile.displayName)"
        )
        return profile.id
    }

    private func resolveOrCreateCustomJumpHost(
        _ jumpDraft: OnboardingJumpHostDraft
    ) -> UUID? {
        let host = jumpDraft.hostname
        let port = jumpDraft.port
        let username = jumpDraft.username

        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate {
                $0.hostname == host && $0.port == port && $0.username == username
            }
        )

        if let existing = try? modelContext.fetch(descriptor), let first = existing.first {
            return first.id
        }

        let passwordKeychainID: String?
        do {
            passwordKeychainID = try storePasswordIfNeeded(
                password: jumpDraft.password,
                authMode: jumpDraft.authMode,
                logContext: "custom jump-host password"
            )
        } catch {
            Log.general.error("Failed to persist custom jump-host password: \(error.localizedDescription, privacy: .private)")
            return nil
        }

        let jumpProfile = ServerProfile(
            name: jumpDraft.name.isEmpty ? jumpDraft.hostname : jumpDraft.name,
            hostname: host,
            port: port,
            username: username,
            passwordKeychainID: passwordKeychainID,
            authModeRaw: jumpDraft.authMode.rawValue,
            preferredKeyIDsData: try? JSONEncoder().encode(jumpDraft.preferredKeyIDs),
            preferredCertificateIDsData: try? JSONEncoder().encode(jumpDraft.preferredCertificateIDs),
            identitiesOnly: jumpDraft.identitiesOnly
        )
        modelContext.insert(jumpProfile)
        return jumpProfile.id
    }

    private func storePasswordIfNeeded(
        password: String,
        authMode: AuthMode,
        logContext: String
    ) throws -> String? {
        guard authMode != .key, !password.isEmpty else { return nil }
        let id = UUID().uuidString
        do {
            try LocalSecureStore.save(id: id, data: Data(password.utf8))
            return id
        } catch {
            Log.general.error("Failed to store \(logContext, privacy: .public): \(error.localizedDescription, privacy: .private)")
            throw error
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
