import StoreKit
import SwiftUI

/// Optional full-access trial and one-time unlock.
struct PaywallView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.dismiss) private var dismiss
    var feature: PremiumFeature? = nil
    let onSubscribed: () -> Void
    var onDemoMode: (() -> Void)? = nil

    private var product: Product? { subscriptionManager.fullAccessProduct }
    private var offersTrial: Bool {
        subscriptionManager.canStartTrial && subscriptionManager.trialProduct != nil && product != nil
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: TermexDesign.Spacing.m) {
                    heroCopy
                    capabilitiesCard
                    trialDetails
                    if let onDemoMode {
                        Button("Enter Demo Mode") {
                            subscriptionManager.isDemoMode = true
                            onDemoMode()
                        }
                        .font(TermexDesign.Typography.action)
                        .frame(minHeight: TermexDesign.Control.minTapSize)
                    }
                }
                .frame(maxWidth: TermexDesign.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, TermexDesign.Spacing.m)
                .padding(.top, TermexDesign.Spacing.s)
                .padding(.bottom, TermexDesign.Spacing.m)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                premiumHeader
                    .padding(.horizontal, TermexDesign.Spacing.m)
                    .padding(.vertical, TermexDesign.Spacing.s)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionBar
                    .frame(maxWidth: TermexDesign.contentMaxWidth)
                    .padding(.horizontal, TermexDesign.Spacing.m)
                    .padding(.vertical, TermexDesign.Spacing.s)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
        .alert("Error", isPresented: .init(
            get: { subscriptionManager.errorMessage != nil },
            set: { if !$0 { subscriptionManager.errorMessage = nil } }
        )) {
            Button("OK") { subscriptionManager.errorMessage = nil }
        } message: {
            Text(subscriptionManager.errorMessage ?? "")
        }
        .task {
            await subscriptionManager.updateSubscriptionStatus()
            switch subscriptionManager.status {
            case .unlocked, .active:
                onSubscribed()
                return
            case .trial, .inactive: break
            }
            if subscriptionManager.products.isEmpty { await subscriptionManager.loadProducts() }
        }
    }

    private var premiumHeader: some View {
        HStack(spacing: TermexDesign.Spacing.m) {
            Image("AppIconOnboarding")
                .resizable()
                .scaledToFit()
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Termex").font(TermexDesign.Typography.display)
                Text("Full Access")
                    .font(TermexDesign.Typography.body)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: TermexDesign.Spacing.s)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(TermexDesign.Typography.action)
                    .foregroundStyle(.secondary)
                    .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("paywall.close")
        }
        .frame(maxWidth: TermexDesign.contentMaxWidth)
    }

    private var heroCopy: some View {
        VStack(alignment: .leading, spacing: TermexDesign.Spacing.s) {
            Text("Unlock Full Access")
                .font(.title2.weight(.semibold))
                .accessibilityIdentifier("paywall.title")
            Text("Every feature. One purchase. Yours forever.")
                .font(TermexDesign.Typography.body)
                .foregroundStyle(.secondary)
            if let feature, !subscriptionManager.isSubscribed {
                Text(feature.upgradeReason)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("paywall.featureReason")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var capabilitiesCard: some View {
        VStack(alignment: .leading, spacing: TermexDesign.Spacing.s) {
            PaywallFeature(systemImage: "terminal.fill", tint: .blue,
                           text: "Unlimited SSH servers and sessions")
            PaywallFeature(systemImage: "folder.fill", tint: .cyan,
                           text: "SFTP uploads and downloads")
            PaywallFeature(systemImage: "rectangle.split.2x2.fill", tint: .green,
                           text: "Split-pane terminal workspaces")
            PaywallFeature(systemImage: "key.fill", tint: .orange,
                           text: "SSH keys and certificates")
            PaywallFeature(systemImage: "arrow.left.arrow.right", tint: .purple,
                           text: "Port forwarding and jump hosts")
            PaywallFeature(systemImage: "icloud.fill", tint: .blue,
                           text: "Snippets and iCloud sync")
            PaywallFeature(systemImage: "sparkles", tint: .purple,
                           text: "Every app feature and future updates")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(TermexDesign.Spacing.m)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
    }

    @ViewBuilder
    private var trialDetails: some View {
        if case .trial(let endDate) = subscriptionManager.status {
            Label(subscriptionManager.hasLegacySubscription
                  ? "Legacy subscription trial ends \(endDate.formatted(date: .abbreviated, time: .shortened))."
                  : "Full-access trial ends \(endDate.formatted(date: .abbreviated, time: .shortened)).",
                  systemImage: "clock")
                .font(TermexDesign.Typography.body)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("paywall.trialStatus")
        }
        if offersTrial {
            VStack(alignment: .leading, spacing: TermexDesign.Spacing.xs) {
                Text("Try the entire app free for 7 days")
                    .font(TermexDesign.Typography.rowTitle)
                Text("The trial ends automatically. You can then keep using basic SSH with two saved servers. SFTP, port forwarding, jump hosts, snippets, iCloud sync and unlimited servers require Full Access. Your saved data stays on your device.")
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionBar: some View {
        VStack(spacing: TermexDesign.Spacing.xs) {
            priceStrip
            Button {
                Task {
                    if await subscriptionManager.purchase() { onSubscribed() }
                }
            } label: {
                Group {
                    if subscriptionManager.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Text("Unlock Full Access")
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: TermexDesign.Control.fullButtonMinHeight)
            }
            .buttonStyle(TermexPrimaryButtonStyle())
            .disabled(subscriptionManager.isLoading || product == nil)
            .accessibilityIdentifier("paywall.unlock")
            if offersTrial {
                Button {
                    Task {
                        if await subscriptionManager.startTrial() { onSubscribed() }
                    }
                } label: {
                    Text("Start 7-day Free Trial")
                }
                .buttonStyle(TermexSecondaryButtonStyle())
                .disabled(subscriptionManager.isLoading)
                .accessibilityIdentifier("paywall.startTrial")
            }
            Text("The free trial never charges you automatically.")
                .font(TermexDesign.Typography.helper)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            legalAndRestoreRow
        }
    }

    @ViewBuilder
    private var priceStrip: some View {
        if let product {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: TermexDesign.Spacing.m) {
                    purchasePromise.fixedSize()
                    Spacer(minLength: TermexDesign.Spacing.xs)
                    priceLabel(product.displayPrice)
                }
                VStack(alignment: .leading, spacing: TermexDesign.Spacing.xs) {
                    purchasePromise
                    priceLabel(product.displayPrice)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(TermexDesign.Spacing.m)
            .background(TermexDesign.Brand.accent.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                    .strokeBorder(TermexDesign.Brand.accent.opacity(0.25), lineWidth: 1)
            }
        } else if subscriptionManager.didLoadProducts && !subscriptionManager.isLoading {
            Text("Purchases are currently unavailable.")
                .font(TermexDesign.Typography.body)
            Button("Try Again") {
                Task { await subscriptionManager.loadProducts() }
            }
            .frame(minHeight: TermexDesign.Control.minTapSize)
            .accessibilityIdentifier("paywall.retry")
        } else {
            ProgressView("Loading purchases")
                .frame(minHeight: TermexDesign.Control.minTapSize)
        }
    }

    private var purchasePromise: some View {
        Text("One payment. No subscription.")
            .font(TermexDesign.Typography.rowTitle)
    }

    private func priceLabel(_ price: String) -> some View {
        Text(price)
            .font(TermexDesign.Typography.display)
            .foregroundStyle(TermexDesign.Brand.accent)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("paywall.price")
    }

    private var legalAndRestoreRow: some View {
        VStack(spacing: 0) {
            Button("Restore Purchases") {
                Task {
                    await subscriptionManager.restorePurchases()
                    if subscriptionManager.isSubscribed { onSubscribed() }
                }
            }
            .font(TermexDesign.Typography.action)
            .frame(minHeight: TermexDesign.Control.minTapSize)
            .buttonStyle(.plain)
            .disabled(subscriptionManager.isLoading)
            .accessibilityIdentifier("paywall.restore")
            HStack(spacing: TermexDesign.Spacing.m) {
                if let url = URL(string: "https://termexapp.eu/terms/") {
                    Link("Terms of Use (EULA)", destination: url)
                        .frame(minHeight: TermexDesign.Control.minTapSize)
                }
                Text("·").foregroundStyle(.tertiary)
                if let url = URL(string: "https://termexapp.eu/privacy/") {
                    Link("Privacy Policy", destination: url)
                        .frame(minHeight: TermexDesign.Control.minTapSize)
                }
            }
            .font(TermexDesign.Typography.caption)
        }
        .foregroundStyle(TermexDesign.Brand.accent)
    }
}

private struct PaywallFeature: View {
    let systemImage: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(spacing: TermexDesign.Spacing.s) {
            Image(systemName: systemImage)
                .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(text)
                .font(TermexDesign.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#Preview {
    PaywallView(onSubscribed: {}).environment(SubscriptionManager.shared)
}
