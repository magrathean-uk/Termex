import Foundation
import Observation
import StoreKit

/// Manages StoreKit 2 subscription lifecycle for Termex
@MainActor
@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()

    // MARK: - Published State

    /// Whether the user currently has an active subscription
    private(set) var isSubscribed = false

    /// Whether the user is in Demo Mode (hidden App Store review bypass)
    var isDemoMode = false {
        didSet {
            UserDefaults.standard.set(isDemoMode, forKey: demoModeKey)
        }
    }

    /// Available products for purchase
    private(set) var products: [Product] = []

    /// Loading state for UI
    private(set) var isLoading = false

    /// Error message for display
    var errorMessage: String?

    #if DEBUG
        /// DEBUG-only toggle to bypass subscription requirement
        var debugBypassEnabled = false
    #endif

    // MARK: - Private Properties

    private let productID = "com.magrathean.Termex.yearly"
    private let keychainKey = "com.magrathean.Termex.subscriptionStatus"
    private let demoModeKey = "com.magrathean.Termex.demoMode"
    private nonisolated(unsafe) var transactionListener: Task<Void, Error>?

    // MARK: - Computed Properties

    /// Returns true if user should have access (subscribed or DEBUG bypass)
    var hasAccess: Bool {
        if isDemoMode { return true }
        #if DEBUG
            return isSubscribed || debugBypassEnabled
        #else
            return isSubscribed
        #endif
    }

    // MARK: - Initialization

    private init() {
        isDemoMode = UserDefaults.standard.bool(forKey: demoModeKey)

        // Check for launch arguments (Debug only)
        #if DEBUG
            if CommandLine.arguments.contains("-DisablePaywall") {
                debugBypassEnabled = true
            }
        #endif

        // Start listening for transactions immediately
        transactionListener = listenForTransactions()

        // Offload Keychain read to prevent Main Thread blocking on launch
        Task.detached {
            if let status = Self.readCachedStatus() {
                await MainActor.run {
                    self.isSubscribed = status
                }
            }

            // Then verify with App Store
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
        do {
            products = try await Product.products(for: [productID])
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
    private func listenForTransactions() -> Task<Void, Error> {
        Task.detached { [weak self] in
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
        var hasActiveSubscription = false

        for await result in Transaction.currentEntitlements {
            do {
                let transaction = try checkVerified(result)
                if transaction.productID == productID {
                    // Check if subscription is still valid
                    if let expirationDate = transaction.expirationDate,
                        expirationDate > Date()
                    {
                        hasActiveSubscription = true
                    }
                }
            } catch {
                // Transaction failed verification
            }
        }

        isSubscribed = hasActiveSubscription
        cacheStatus(hasActiveSubscription)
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
        UserDefaults.standard.set(isActive, forKey: keychainKey)
    }

    /// Loads cached subscription status from UserDefaults
    nonisolated private static func readCachedStatus() -> Bool? {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "com.magrathean.Termex.subscriptionStatus") != nil {
            return defaults.bool(forKey: "com.magrathean.Termex.subscriptionStatus")
        }
        return nil
    }

    private func loadCachedStatus() {
        // Legacy wrapper - unused.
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
