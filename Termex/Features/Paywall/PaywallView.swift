import StoreKit
import SwiftUI
import UIKit

/// Subscription paywall screen
struct PaywallView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.dismiss) private var dismiss

    let onSubscribed: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            // Header
            VStack(spacing: 12) {
                Image("AppIconOnboarding")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 12, x: 0, y: 6)

                Text("Unlock Termex")
                    .font(.title)
                    .fontWeight(.bold)

                Text("Get unlimited access to all features")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Features included
            VStack(alignment: .leading, spacing: 12) {
                PaywallFeature(text: "Unlimited server connections")
                PaywallFeature(text: "Multi-terminal workspace")
                PaywallFeature(text: "SSH key management")
                PaywallFeature(text: "Port forwarding")
                PaywallFeature(text: "Certificate support")
                PaywallFeature(text: "All future updates")
            }
            .padding(.horizontal, 32)

            Spacer()

            // Trial + Pricing Card
            if let product = subscriptionManager.products.first {
                let hasTrial = product.subscription?.introductoryOffer != nil
                VStack(spacing: 8) {
                    if hasTrial {
                        Text("7-day free trial")
                            .font(.headline)
                            .fontWeight(.semibold)

                        Text("then \(product.displayPrice)/year")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(product.displayPrice)/year")
                            .font(.headline)
                            .fontWeight(.semibold)
                    }

                    Text("Cancel anytime")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text("Loading subscription...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Subscribe Button
            Button {
                Task {
                    let success = await subscriptionManager.purchase()
                    if success {
                        onSubscribed()
                    }
                }
            } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Text(
                            subscriptionManager.products.first?.subscription?.introductoryOffer
                                != nil
                                ? "Start Free Trial"
                                : "Subscribe Now")
                        if let price = subscriptionManager.products.first?.displayPrice {
                            Text("then \(price)/year")
                                .font(.caption)
                                .opacity(0.8)
                        }
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding()
                .background(
                    LinearGradient(
                        colors: [.blue, .purple],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(subscriptionManager.isLoading || subscriptionManager.products.isEmpty)
            .padding(.horizontal, 24)

            // Restore Button
            Button("Restore Purchases") {
                Task {
                    await subscriptionManager.restorePurchases()
                    if subscriptionManager.isSubscribed {
                        onSubscribed()
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            // Legal Links
            HStack(spacing: 16) {
                Link(
                    "Terms of Service",
                    destination: URL(string: "https://magrathean.uk/apps/termex/terms")!)
                Text("•")
                    .foregroundStyle(.secondary)
                Link(
                    "Privacy Policy",
                    destination: URL(string: "https://magrathean.uk/apps/termex/privacy")!)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom, 16)
        }
        .background(Color(uiColor: .systemBackground))
        .alert(
            "Error",
            isPresented: .init(
                get: { subscriptionManager.errorMessage != nil },
                set: { if !$0 { subscriptionManager.errorMessage = nil } }
            )
        ) {
            Button("OK") { subscriptionManager.errorMessage = nil }
        } message: {
            Text(subscriptionManager.errorMessage ?? "")
        }
        .task {
            if subscriptionManager.products.isEmpty {
                await subscriptionManager.loadProducts()
            }
        }
    }
}

// MARK: - Paywall Feature Row

private struct PaywallFeature: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(text)
                .font(.subheadline)
        }
    }
}

#Preview {
    PaywallView(onSubscribed: {})
        .environment(SubscriptionManager.shared)
}
