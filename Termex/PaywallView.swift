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
                Image(systemName: "star.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.yellow)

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

            // Pricing Card
            if let product = subscriptionManager.products.first {
                VStack(spacing: 8) {
                    // Trial badge
                    if product.subscription?.introductoryOffer != nil {
                        Text("7-DAY FREE TRIAL")
                            .font(.caption)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color.green)
                            .clipShape(Capsule())
                    }

                    Text(product.displayPrice + "/year")
                        .font(.title2)
                        .fontWeight(.semibold)

                    if product.subscription?.introductoryOffer != nil {
                        Text("Cancel anytime during trial")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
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
