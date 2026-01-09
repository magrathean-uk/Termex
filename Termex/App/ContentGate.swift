import SwiftUI

/// Root-level view that gates app access behind subscription
struct ContentGate: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showPaywall = false

    var body: some View {
        Group {
            if !hasCompletedOnboarding {
                // First launch: show onboarding → paywall
                OnboardingView {
                    if subscriptionManager.hasAccess {
                        hasCompletedOnboarding = true
                    } else {
                        showPaywall = true
                    }
                }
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
}

#Preview("Onboarding") {
    ContentGate()
        .environment(SubscriptionManager.shared)
}
