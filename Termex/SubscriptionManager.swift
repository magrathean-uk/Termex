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
    private nonisolated(unsafe) var transactionListener: Task<Void, Error>?

    // MARK: - Computed Properties

    /// Returns true if user should have access (subscribed or DEBUG bypass)
    var hasAccess: Bool {
        #if DEBUG
            return isSubscribed || debugBypassEnabled
        #else
            return isSubscribed
        #endif
    }

    // MARK: - Initialization

    private init() {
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

    // MARK: - Keychain Caching

    /// Caches subscription status in Keychain for faster app launch
    private func cacheStatus(_ isActive: Bool) {
        let data = Data([isActive ? 1 : 0])
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: keychainKey,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        SecItemDelete(query as CFDictionary)
        SecItemAdd(query as CFDictionary, nil)
    }

    /// Loads cached subscription status from Keychain
    nonisolated private static func readCachedStatus() -> Bool? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "com.magrathean.Termex.subscriptionStatus",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecSuccess,
            let data = result as? Data,
            let byte = data.first
        {
            return byte == 1
        }
        return nil
    }

    private func loadCachedStatus() {
        // Legacy wrapper if needed, or remove.
        // Keeping this method signature if needed, but it's now unused in init.
        // We can remove it or redirect.
        // For minimal diff, let's just leave the helper but update usage.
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
