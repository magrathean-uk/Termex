import Foundation
import Observation
import SSHCore
import StoreKit

/// Manages StoreKit 2 subscription lifecycle for Termex
@MainActor
@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()

    enum Status: String {
        case active
        case trial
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

    private let productID = "com.magrathean.Termex.yearly"
    private let cachedStatusKey = "com.magrathean.Termex.subscriptionStatus"
    private let demoModeKey = "com.magrathean.Termex.demoMode"
    private nonisolated(unsafe) var transactionListener: Task<Void, Never>?

    // MARK: - Computed Properties

    /// Returns true if user should have access (subscribed or DEV_UNLOCK bypass)
    var hasAccess: Bool {
        if isDemoMode { return true }
        if isSubscribed { return true }
        #if DEV_UNLOCK
            return true
        #else
            return false
        #endif
    }

    // MARK: - Initialization

    private init() {
        isDemoMode = UserDefaults.standard.bool(forKey: demoModeKey)
        syncSSHConnectionPolicy()

        // Start listening for transactions immediately
        transactionListener = listenForTransactions()

        Task { [weak self] in
            guard let self else { return }
            if let status = Self.readCachedStatus() {
                self.isSubscribed = status
                self.status = status ? .active : .inactive
            }

            await self.loadProducts()
            await self.updateSubscriptionStatus()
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
            products = try await Product.products(for: [productID])
            if products.isEmpty {
                errorMessage = "No subscriptions are currently available."
            }
        } catch {
            errorMessage = "Failed to load products: \(error.localizedDescription)"
        }
    }

    /// Initiates a purchase of the yearly subscription
    func purchase() async -> Bool {
        guard let product = products.first else {
            errorMessage = "Product not available"
            return false
        }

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
                guard transaction.productID == productID else { continue }
                guard transaction.revocationDate == nil else { continue }

                // Auto-renewable subscriptions should have an expiration date.
                guard let expirationDate = transaction.expirationDate,
                    expirationDate > Date()
                else {
                    continue
                }

                if transaction.offerType == .introductory {
                    if nextStatus == .inactive {
                        nextStatus = .trial
                    }
                } else {
                    nextStatus = .active
                }
            } catch {
                // Transaction failed verification
            }
        }

        status = nextStatus
        isSubscribed = nextStatus == .active || nextStatus == .trial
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
    nonisolated private static func readCachedStatus() -> Bool? {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "com.magrathean.Termex.subscriptionStatus") != nil {
            return defaults.bool(forKey: "com.magrathean.Termex.subscriptionStatus")
        }
        return nil
    }

    private func syncSSHConnectionPolicy() {
        let allowsConnections = !isDemoMode
        Task {
            await SSHClient.shared.setNetworkConnectionsAllowed(allowsConnections)
        }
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
