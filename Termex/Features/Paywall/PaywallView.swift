import Foundation
import StoreKit
import SwiftUI

/// Subscription paywall screen
struct PaywallView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager

    let onSubscribed: () -> Void
    var onDemoMode: (() -> Void)? = nil
    @State private var didRunInitialEntitlementCheck = false

    private var product: Product? {
        subscriptionManager.products.first
    }

    private var introductoryOffer: Product.SubscriptionOffer? {
        product?.subscription?.introductoryOffer
    }

    private var hasFreeTrial: Bool {
        introductoryOffer?.paymentMode == .freeTrial
    }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            // Header
            VStack(spacing: 12) {
                Image("AppIconOnboarding")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 12, x: 0, y: 6)

                Text("Unlock Termex")
                    .font(.title)
                    .fontWeight(.bold)

                Text("Your full-featured SSH client for iOS")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Features included
            VStack(alignment: .leading, spacing: 12) {
                PaywallFeature(text: "Unlimited SSH server connections")
                PaywallFeature(text: "Multi-terminal workspace with split panes")
                PaywallFeature(text: "SSH key & certificate management")
                PaywallFeature(text: "Local, remote, and dynamic port forwarding")
                PaywallFeature(text: "SSH config import & proxy jump chains")
                PaywallFeature(text: "All future updates included")
            }
            .padding(.horizontal, 32)

            Spacer()

            // Trial + Pricing Card
            if let product {
                VStack(spacing: 12) {
                    Text(product.displayName)
                        .font(.headline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)

                    VStack(spacing: 4) {
                        Text(product.displayPrice)
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)

                        if let recurringLine = recurringLine(for: product) {
                            Text(recurringLine)
                                .font(.headline)
                                .foregroundStyle(.primary)
                        }
                    }

                    if let trialLine = trialLine(for: product) {
                        Text("Eligible new subscribers get \(trialLine.lowercased()).")
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Text("Auto-renews unless cancelled at least 24 hours before renewal.")
                        .font(TermexDesign.Typography.chromeMeta)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.card))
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
                        Text("Subscribe Now")
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: TermexDesign.Control.fullButtonMinHeight)
                .padding(.horizontal, TermexDesign.Spacing.m)
                .background(
                    LinearGradient(
                        colors: [.blue, .purple],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.control))
            }
            .disabled(subscriptionManager.isLoading || subscriptionManager.products.isEmpty)
            .padding(.horizontal, 24)

            if let product, let purchaseDisclosure = purchaseDisclosure(for: product) {
                Text(purchaseDisclosure)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            if let onDemoMode {
                Button("Enter Demo Mode") {
                    subscriptionManager.isDemoMode = true
                    onDemoMode()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            }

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
                if let termsURL = URL(string: "https://magrathean.uk/apps/termex/terms") {
                    Link("Terms of Use (EULA)", destination: termsURL)
                }
                Text("•")
                    .foregroundStyle(.secondary)
                if let privacyURL = URL(string: "https://magrathean.uk/apps/termex/privacy") {
                    Link("Privacy Policy", destination: privacyURL)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom, 16)
        }
        .background(Color(.systemBackground))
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
            guard !didRunInitialEntitlementCheck else { return }
            didRunInitialEntitlementCheck = true

            await subscriptionManager.updateSubscriptionStatus()
            if subscriptionManager.isSubscribed {
                onSubscribed()
                return
            }

            if subscriptionManager.products.isEmpty {
                await subscriptionManager.loadProducts()
            }
        }
    }

    private func trialLine(for product: Product) -> String? {
        guard let offer = product.subscription?.introductoryOffer else { return nil }
        guard offer.paymentMode == .freeTrial else { return nil }
        return "\(offer.period.readableDuration) free trial"
    }

    private func recurringLine(for product: Product) -> String? {
        guard let period = product.subscription?.subscriptionPeriod else {
            return nil
        }

        return "Billed every \(period.readableDuration)"
    }

    private func purchaseDisclosure(for product: Product) -> String? {
        guard let period = product.subscription?.subscriptionPeriod else { return nil }
        if hasFreeTrial {
            return "\(trialLine(for: product) ?? "") then \(product.displayPrice) billed every \(period.readableDuration)."
        }
        return "\(product.displayPrice) billed every \(period.readableDuration)."
    }
}

// MARK: - Paywall Feature Row

private struct PaywallFeature: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                .foregroundStyle(.green)
            Text(text)
                .font(TermexDesign.Typography.rowSubtitle)
        }
    }
}

#Preview {
    PaywallView(onSubscribed: {})
        .environment(SubscriptionManager.shared)
}

private extension Product.SubscriptionPeriod {
    var readableDuration: String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1

        switch unit {
        case .day:
            formatter.allowedUnits = [.day]
        case .week:
            formatter.allowedUnits = [.weekOfMonth]
        case .month:
            formatter.allowedUnits = [.month]
        case .year:
            formatter.allowedUnits = [.year]
        @unknown default:
            formatter.allowedUnits = [.day]
        }

        let components: DateComponents
        switch unit {
        case .day:
            components = DateComponents(day: value)
        case .week:
            components = DateComponents(weekOfMonth: value)
        case .month:
            components = DateComponents(month: value)
        case .year:
            components = DateComponents(year: value)
        @unknown default:
            components = DateComponents(day: value)
        }

        if let localized = formatter.string(from: components), !localized.isEmpty {
            return localized
        }

        let fallbackUnit: String
        switch unit {
        case .day:
            fallbackUnit = value == 1 ? "day" : "days"
        case .week:
            fallbackUnit = value == 1 ? "week" : "weeks"
        case .month:
            fallbackUnit = value == 1 ? "month" : "months"
        case .year:
            fallbackUnit = value == 1 ? "year" : "years"
        @unknown default:
            fallbackUnit = value == 1 ? "period" : "periods"
        }

        return "\(value) \(fallbackUnit)"
    }
}
