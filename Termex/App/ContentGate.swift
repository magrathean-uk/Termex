import SwiftUI
import SwiftData

/// Root-level view that gates app access behind subscription
struct ContentGate: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.modelContext) private var modelContext
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showPaywall = false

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
    }

    private func seedDemoData() {
        let demoServer = ServerProfile(
            name: "Demo Server",
            hostname: "demo.termex.app",
            port: 22,
            username: "demo_user"
        )
        modelContext.insert(demoServer)
    }
}

#Preview("Onboarding") {
    ContentGate()
        .environment(SubscriptionManager.shared)
}
