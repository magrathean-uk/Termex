import Foundation
import StoreKit
import SwiftUI

/// Subscription paywall screen
struct PaywallView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.dismiss) private var dismiss

    /// When presented for a specific gated feature, shows a contextual reason.
    var feature: PremiumFeature? = nil
    let onSubscribed: () -> Void
    var onDemoMode: (() -> Void)? = nil
    @State private var didRunInitialEntitlementCheck = false
    @State private var selectedProductID: String?

    private var product: Product? {
        if let selectedProductID,
           let match = subscriptionManager.products.first(where: { $0.id == selectedProductID }) {
            return match
        }
        return subscriptionManager.products.first
    }

    private var introductoryOffer: Product.SubscriptionOffer? {
        product?.subscription?.introductoryOffer
    }

    private var hasFreeTrial: Bool {
        introductoryOffer?.paymentMode == .freeTrial
    }

    var body: some View {
        ScrollView {
        VStack(spacing: 24) {
            // Header
            VStack(spacing: 12) {
                Image("AppIconOnboarding")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 12, x: 0, y: 6)

                Text("Unlock Termex")
                    .font(TermexDesign.Typography.display)
                    .fontWeight(.bold)

                Text("Your full-featured SSH client for iOS")
                    .font(TermexDesign.Typography.body)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)

            if let feature {
                Text(feature.upgradeReason)
                    .font(TermexDesign.Typography.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .accessibilityIdentifier("paywall.featureReason")
            }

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

            // Plan picker (yearly / monthly) when more than one is available.
            if subscriptionManager.products.count > 1 {
                Picker("Plan", selection: Binding(
                    get: { product?.id ?? subscriptionManager.products.first?.id ?? "" },
                    set: { selectedProductID = $0 }
                )) {
                    ForEach(subscriptionManager.products, id: \.id) { plan in
                        Text(planLabel(for: plan)).tag(plan.id)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 24)
            }

            // Trial + Pricing Card
            if let product {
                VStack(spacing: 12) {
                    Text(product.displayName)
                        .font(TermexDesign.Typography.rowTitle)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)

                    VStack(spacing: 4) {
                        Text(product.displayPrice)
                            .font(TermexDesign.Typography.display)
                            .foregroundStyle(.primary)

                        if let recurringLine = recurringLine(for: product) {
                            Text(recurringLine)
                                .font(TermexDesign.Typography.rowTitle)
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
                .background {
                    RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                        .fill(TermexDesign.Brand.heroGradient)
                }
                .glassEffect(.regular, in: .rect(cornerRadius: TermexDesign.Radius.card))
                .overlay {
                    RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                        .stroke(TermexDesign.Brand.accent.opacity(0.25), lineWidth: 1)
                }
                .padding(.horizontal, 24)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text("Loading subscription")
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Subscribe Button
            Button {
                Task {
                    let success: Bool
                    if let product {
                        success = await subscriptionManager.purchase(product)
                    } else {
                        success = await subscriptionManager.purchase()
                    }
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
                .font(TermexDesign.Typography.rowTitle)
                .frame(maxWidth: .infinity)
                .frame(minHeight: TermexDesign.Control.fullButtonMinHeight)
            }
            .buttonStyle(.glassProminent)
            .tint(.blue)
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
                .font(TermexDesign.Typography.action)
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
            .font(TermexDesign.Typography.body)
            .foregroundStyle(.secondary)

            // Free-tier escape hatch — the app is usable without subscribing.
            Button("Not Now") {
                dismiss()
            }
            .font(TermexDesign.Typography.body)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("paywall.notNow")

            // Legal Links
            HStack(spacing: 16) {
                if let termsURL = URL(string: "https://termexapp.eu/terms/") {
                    Link("Terms of Use (EULA)", destination: termsURL)
                }
                Text("•")
                    .foregroundStyle(.secondary)
                if let privacyURL = URL(string: "https://termexapp.eu/privacy/") {
                    Link("Privacy Policy", destination: privacyURL)
                }
            }
            .font(TermexDesign.Typography.caption)
            .foregroundStyle(.secondary)
            .padding(.bottom, 16)
        }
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

    private func planLabel(for product: Product) -> String {
        switch product.subscription?.subscriptionPeriod.unit {
        case .year: return "Yearly"
        case .month: return "Monthly"
        case .week: return "Weekly"
        case .day: return "Daily"
        default: return product.displayName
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
            Image(systemName: "checkmark")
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
