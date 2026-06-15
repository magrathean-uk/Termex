import Foundation
import Observation
import StoreKit

/// Manages StoreKit 2 subscription lifecycle for Termex
@MainActor
@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()
    nonisolated static let demoModeDefaultsKey = "com.magrathean.TermexApp.demoMode"
    nonisolated static let legacyDemoModeDefaultsKey = "com.magrathean.Termex.demoMode"

    enum Status: Equatable {
        case active(renewalDate: Date?)
        case trial(endDate: Date)
        case inactive
    }

    // MARK: - Published State

    /// Whether the user currently has an active subscription
    private(set) var isSubscribed = false

    /// Current subscription status used by onboarding/paywall decisions
    private(set) var status: Status = .inactive

    /// Whether the user is in Demo Mode (hidden App Store review bypass)
    var isDemoMode = false {
        didSet {
            UserDefaults.standard.set(isDemoMode, forKey: demoModeKey)
            syncSSHConnectionPolicy()
        }
    }

    /// Available products for purchase
    private(set) var products: [Product] = []

    /// Loading state for UI
    private(set) var isLoading = false

    /// Error message for display
    var errorMessage: String?

    // MARK: - Private Properties

    private let cachedStatusKey = "com.magrathean.TermexApp.subscriptionStatus"
    private let demoModeKey = "com.magrathean.TermexApp.demoMode"
    private let legacyCachedStatusKey = "com.magrathean.Termex.subscriptionStatus"
    @ObservationIgnored private var transactionListener: Task<Void, Never>?

    /// Monthly companion to the yearly subscription, same subscription group.
    nonisolated static let monthlyProductID = "04"

    private var productID: String {
        let configuredID = Bundle.main.object(forInfoDictionaryKey: "TERMEX_SUBSCRIPTION_PRODUCT_ID") as? String
        let trimmed = configuredID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "03" : trimmed
    }

    /// Every product ID that grants Pro (yearly + monthly).
    private var entitlingProductIDs: Set<String> {
        [productID, Self.monthlyProductID]
    }

    // MARK: - Computed Properties

    /// Whether the user has the Termex Pro entitlement (active/trial subscriber
    /// or demo mode). The free tier remains usable without this.
    var isPro: Bool {
        #if DEBUG
        // Test/screenshot hook: let a launch arg exercise the free-tier paywall
        // in debug builds, which otherwise always report Pro.
        if ProcessInfo.processInfo.arguments.contains("-TERMEX_UI_TEST_FORCE_FREE") {
            return isDemoMode || isSubscribed
        }
        return true
        #else
        if isDemoMode { return true }
        return isSubscribed
        #endif
    }

    /// Back-compat alias retained for existing call sites.
    var hasAccess: Bool { isPro }

    /// Whether a premium feature is unlocked.
    func isEntitled(to feature: PremiumFeature) -> Bool {
        FreemiumPolicy.isEntitled(to: feature, isPro: isPro)
    }

    /// Whether another server may be saved under the free-tier limit.
    func canAddServer(currentServerCount: Int) -> Bool {
        FreemiumPolicy.canAddServer(isPro: isPro, currentServerCount: currentServerCount)
    }

    // MARK: - Initialization

    private init() {
        isDemoMode = Self.isDemoModeEnabled()

        // Read cached subscription status synchronously so ContentGate
        // never briefly shows the paywall on launch.
        if let cachedActive = Self.readCachedStatus(
            primaryKey: "com.magrathean.TermexApp.subscriptionStatus",
            legacyKey: "com.magrathean.Termex.subscriptionStatus"
        ) {
            isSubscribed = cachedActive
            status = cachedActive ? .active(renewalDate: nil) : .inactive
        }

        syncSSHConnectionPolicy()

        // Start listening for transactions immediately
        transactionListener = listenForTransactions()

        Task { [weak self] in
            guard let self else { return }
            await self.updateSubscriptionStatus()
            await self.loadProducts()
        }
    }

    deinit {
        transactionListener?.cancel()
    }

    // MARK: - Public Methods

    /// Fetches available products from the App Store
    func loadProducts() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let loaded = try await Product.products(for: Array(entitlingProductIDs))
            // Yearly first, then monthly — stable order for the paywall.
            products = loaded.sorted { lhs, rhs in
                (lhs.subscription?.subscriptionPeriod.unit == .year ? 0 : 1)
                    < (rhs.subscription?.subscriptionPeriod.unit == .year ? 0 : 1)
            }
            if products.isEmpty {
                errorMessage = "No subscriptions are currently available."
            }
        } catch {
            errorMessage = "Failed to load products: \(error.localizedDescription)"
        }
    }

    /// Purchases the default (yearly) product.
    func purchase() async -> Bool {
        guard let product = products.first else {
            errorMessage = "Product not available"
            return false
        }
        return await purchase(product)
    }

    /// Initiates a purchase of a specific product (yearly or monthly).
    func purchase(_ product: Product) async -> Bool {
        isLoading = true
        defer { isLoading = false }

        do {
            let result = try await product.purchase()

            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await updateSubscriptionStatus()
                await transaction.finish()
                return true

            case .userCancelled:
                return false

            case .pending:
                errorMessage = "Purchase pending approval"
                return false

            @unknown default:
                return false
            }
        } catch {
            errorMessage = "Purchase failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Restores previous purchases
    func restorePurchases() async {
        isLoading = true
        defer { isLoading = false }

        do {
            try await AppStore.sync()
            await updateSubscriptionStatus()
            if !isSubscribed {
                errorMessage = "No active subscription was found for this Apple Account."
            }
        } catch {
            errorMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Private Methods

    /// Listens for transaction updates in real-time
    private func listenForTransactions() -> Task<Void, Never> {
        Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { continue }
                if case .verified(let transaction) = result {
                    await self.updateSubscriptionStatus()
                    await transaction.finish()
                }
            }
        }
    }

    /// Checks current entitlements and updates subscription status
    func updateSubscriptionStatus() async {
        var nextStatus: Status = .inactive

        for await result in Transaction.currentEntitlements {
            do {
                let transaction = try checkVerified(result)
                guard entitlingProductIDs.contains(transaction.productID) else { continue }
                guard transaction.revocationDate == nil else { continue }

                // Auto-renewable subscriptions should have an expiration date.
                guard let expirationDate = transaction.expirationDate,
                      expirationDate > Date()
                else {
                    continue
                }

                if let offer = transaction.offer, offer.type == .introductory {
                    if case .inactive = nextStatus {
                        nextStatus = .trial(endDate: expirationDate)
                    }
                } else {
                    nextStatus = .active(renewalDate: expirationDate)
                }
            } catch {
                // Transaction failed verification
            }
        }

        status = nextStatus
        switch nextStatus {
        case .active, .trial:
            isSubscribed = true
        case .inactive:
            isSubscribed = false
        }
        cacheStatus(isSubscribed)
    }

    /// Verifies a transaction result
    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw StoreError.verificationFailed
        case .verified(let safe):
            return safe
        }
    }

    // MARK: - UserDefaults Caching

    /// Caches subscription status in UserDefaults for faster app launch
    private func cacheStatus(_ isActive: Bool) {
        UserDefaults.standard.set(isActive, forKey: cachedStatusKey)
    }

    /// Loads cached subscription status from UserDefaults
    nonisolated private static func readCachedStatus(primaryKey: String, legacyKey: String) -> Bool?
    {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: primaryKey) != nil {
            return defaults.bool(forKey: primaryKey)
        }
        if defaults.object(forKey: legacyKey) != nil {
            return defaults.bool(forKey: legacyKey)
        }
        return nil
    }

    private func syncSSHConnectionPolicy() {
        let allowsConnections = !isDemoMode
        Task {
            await SSHTransportAdapter.live.setNetworkPolicy(allowsConnections)
        }
    }

    nonisolated static func isDemoModeEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: demoModeDefaultsKey) != nil {
            return defaults.bool(forKey: demoModeDefaultsKey)
        }
        return defaults.bool(forKey: legacyDemoModeDefaultsKey)
    }
}

// MARK: - Errors

enum StoreError: LocalizedError {
    case verificationFailed
    case productNotFound

    var errorDescription: String? {
        switch self {
        case .verificationFailed:
            return "Transaction verification failed"
        case .productNotFound:
            return "Product not found"
        }
    }
}
