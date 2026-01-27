import SwiftUI
import SwiftData

/// Root-level view that gates app access behind subscription
struct ContentGate: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.modelContext) private var modelContext
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showPaywall = false
    @State private var showDemo = false

    var body: some View {
        Group {
            if !hasCompletedOnboarding {
                // First launch: show onboarding → paywall
                OnboardingView(
                    onContinue: {
                        if subscriptionManager.hasAccess {
                            hasCompletedOnboarding = true
                        } else {
                            showPaywall = true
                        }
                    },
                    onDemoMode: {
                        subscriptionManager.isDemoMode = true
                        hasCompletedOnboarding = true
                        seedDemoData()
                        showDemo = true
                    }
                )
                .sheet(isPresented: $showPaywall) {
                    PaywallView {
                        hasCompletedOnboarding = true
                    }
                    .environment(subscriptionManager)
                    .interactiveDismissDisabled()
                }
            } else if subscriptionManager.hasAccess {
                // Active subscription or DEBUG bypass
                RootView()
            } else {
                // Lapsed subscription: show paywall
                PaywallView {
                    // Already onboarded, just need subscription
                }
                .environment(subscriptionManager)
            }
        }
        .animation(.easeInOut, value: subscriptionManager.hasAccess)
        .sheet(isPresented: $showDemo) {
            DemoTerminalView()
        }
        .onAppear {
            if subscriptionManager.isDemoMode {
                seedDemoData()
            }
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
            name: "List Deployments",
            command: "kubectl get deploy -A"
        )
        modelContext.insert(demoSnippet)

        try? modelContext.save()
    }
}

#Preview("Onboarding") {
    ContentGate()
        .environment(SubscriptionManager.shared)
}
