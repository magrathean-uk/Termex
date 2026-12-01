import Foundation
import Observation
import StoreKit

/// StoreKit 2 full access manager. Keeps its historical name at environment injection sites.
@MainActor
@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()
    nonisolated static let demoModeDefaultsKey = "com.magrathean.TermexApp.demoMode"
    nonisolated static let legacyDemoModeDefaultsKey = "com.magrathean.Termex.demoMode"
    nonisolated static let entitlementCacheKey = "com.magrathean.TermexApp.fullAccessEntitlement"
    nonisolated static let trialClaimedKey = "com.magrathean.TermexApp.trialClaimed"

    typealias Status = PurchaseEntitlement
    private(set) var status: Status = .inactive
    private(set) var hasClaimedTrial = false
    private(set) var hasLegacySubscription = false
    private(set) var products: [Product] = []
    private(set) var isLoading = false
    private(set) var didLoadProducts = false
    /// True once a StoreKit entitlement refresh has completed. Until then a non-Pro `status`
    /// only means "not loaded yet", not confirmed free access.
    private(set) var hasSettledEntitlement = false
    var errorMessage: String?
    #if DEBUG
    private(set) var verifiedTransactionEnvironment = ""
    #endif

    var isDemoMode = false {
        didSet {
            UserDefaults.standard.set(isDemoMode, forKey: Self.demoModeDefaultsKey)
            syncSSHConnectionPolicy()
        }
    }

    @ObservationIgnored private var transactionListener: Task<Void, Never>?
    @ObservationIgnored private var expirationTask: Task<Void, Never>?
    @ObservationIgnored private var entitlementRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsEntitlementRefresh = false

    var fullAccessProduct: Product? {
        products.first { $0.id == TermexPurchaseCatalog.fullAccessProductID }
    }

    var trialProduct: Product? {
        products.first { $0.id == TermexPurchaseCatalog.trialProductID }
    }

    /// Compatibility for existing callers; includes a valid trial.
    var isSubscribed: Bool { status.hasAccess(at: Date()) }
    var canStartTrial: Bool { !hasClaimedTrial && !isSubscribed }

    var isPro: Bool {
        #if DEBUG
        if !ProcessInfo.processInfo.arguments.contains("-TERMEX_UI_TEST_FORCE_FREE") {
            return true
        }
        #endif
        return isDemoMode || isSubscribed
    }

    var hasAccess: Bool { isPro }

    /// Server-limit state for `ServerProfileWriter`: never enforced before entitlement settles.
    var serverLimitAccess: ServerLimitAccess {
        ServerLimitAccess(isPro: isPro, entitlementSettled: hasSettledEntitlement)
    }

    func isEntitled(to feature: PremiumFeature) -> Bool {
        FreemiumPolicy.isEntitled(to: feature, isPro: isPro)
    }

    init() {
        isDemoMode = Self.isDemoModeEnabled()
        hasClaimedTrial = UserDefaults.standard.bool(forKey: Self.trialClaimedKey)
        // Date-aware cache prevents an expired trial/subscription unlocking at launch.
        // The historical Boolean cache cannot establish a permanent purchase.
        if let data = UserDefaults.standard.data(forKey: Self.entitlementCacheKey),
           let cached = try? JSONDecoder().decode(Status.self, from: data),
           cached.hasAccess(at: Date()) {
            status = cached
            if case .active = cached { hasLegacySubscription = true }
        }
        scheduleExpiration()
        syncSSHConnectionPolicy()
        transactionListener = listenForTransactions()
        Task { [weak self] in
            guard let self else { return }
            await self.updateSubscriptionStatus()
            await self.loadProducts()
        }
    }

    deinit {
        transactionListener?.cancel()
        expirationTask?.cancel()
        entitlementRefreshTask?.cancel()
    }

    func loadProducts() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false; didLoadProducts = true }
        do {
            products = try await Product.products(for: [
                TermexPurchaseCatalog.fullAccessProductID,
                TermexPurchaseCatalog.trialProductID
            ]).filter { $0.type == .nonConsumable }
            if fullAccessProduct == nil {
                errorMessage = "Full Access is currently unavailable. Please try again."
            }
        } catch {
            errorMessage = "Failed to load purchases: \(error.localizedDescription)"
        }
    }

    func purchase() async -> Bool {
        guard let product = fullAccessProduct else {
            errorMessage = "Full Access is currently unavailable. Please try again."
            return false
        }
        return await purchase(product)
    }

    func startTrial() async -> Bool {
        guard canStartTrial, let product = trialProduct else {
            errorMessage = "The seven-day trial is unavailable or has already been used."
            return false
        }
        return await purchase(product)
    }

    private func purchase(_ product: Product) async -> Bool {
        guard !isLoading else { return false }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            switch try await product.purchase() {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await updateSubscriptionStatus()
                await transaction.finish()
                return isSubscribed
            case .userCancelled: return false
            case .pending:
                errorMessage = "Purchase pending approval"
                return false
            @unknown default: return false
            }
        } catch {
            errorMessage = "Purchase failed: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func restorePurchases() async -> Bool? {
        guard !isLoading else { return nil }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            try await AppStore.sync()
            await updateSubscriptionStatus()
            if !isSubscribed {
                errorMessage = hasClaimedTrial
                    ? "Your seven-day trial has ended. No Full Access purchase or active subscription was found."
                    : "No Full Access purchase or active trial was found for this Apple Account."
            }
            return isSubscribed
        } catch {
            errorMessage = "Restore failed: \(error.localizedDescription)"
            return false
        }
    }

    private func listenForTransactions() -> Task<Void, Never> {
        Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                if case .verified(let transaction) = result,
                   Self.isRecognizedProduct(transaction.productID) {
                    await self.updateSubscriptionStatus()
                    await transaction.finish()
                }
            }
        }
    }

    func updateSubscriptionStatus() async {
        if let task = entitlementRefreshTask {
            needsEntitlementRefresh = true
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.needsEntitlementRefresh = false
                await self.refreshEntitlements()
            } while self.needsEntitlementRefresh && !Task.isCancelled
        }
        entitlementRefreshTask = task
        await task.value
        entitlementRefreshTask = nil
    }

    private func refreshEntitlements() async {
        var nextStatus: Status = .inactive
        var claimedTrial = hasClaimedTrial
        var legacySubscription = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            #if DEBUG
            verifiedTransactionEnvironment = transaction.environment == .xcode ? "Xcode" : "Other"
            #endif
            if transaction.productID == TermexPurchaseCatalog.trialProductID { claimedTrial = true }
            let candidate = Status.resolve(
                productID: transaction.productID,
                originalPurchaseDate: transaction.originalPurchaseDate,
                expirationDate: transaction.expirationDate,
                isRevoked: transaction.revocationDate != nil,
                isUpgraded: transaction.isUpgraded,
                isIntroductoryOffer: transaction.offer?.type == .introductory,
                now: Date()
            )
            if TermexPurchaseCatalog.legacySubscriptionProductIDs.contains(transaction.productID),
               candidate.hasAccess(at: Date()) { legacySubscription = true }
            nextStatus = candidate.preferred(over: nextStatus)
        }
        // Trial history counts as used after revocation, reinstall or restore.
        if !claimedTrial {
            for await result in Transaction.all {
                if case .verified(let transaction) = result,
                   transaction.productID == TermexPurchaseCatalog.trialProductID {
                    claimedTrial = true
                    break
                }
            }
        }
        status = nextStatus.hasAccess(at: Date()) ? nextStatus : .inactive
        hasClaimedTrial = claimedTrial
        hasLegacySubscription = legacySubscription
        hasSettledEntitlement = true
        UserDefaults.standard.set(claimedTrial, forKey: Self.trialClaimedKey)
        if let data = try? JSONEncoder().encode(status) {
            UserDefaults.standard.set(data, forKey: Self.entitlementCacheKey)
        }
        scheduleExpiration()
    }

    private func scheduleExpiration() {
        expirationTask?.cancel()
        guard let endDate = status.expirationDate else { return }
        expirationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, endDate.timeIntervalSinceNow))) }
            catch { return }
            guard let self else { return }
            // Revoke expired access before awaiting StoreKit in a long-open app.
            if !self.status.hasAccess(at: Date()) { self.status = .inactive }
            await self.updateSubscriptionStatus()
        }
    }

    private static func isRecognizedProduct(_ id: String) -> Bool {
        id == TermexPurchaseCatalog.fullAccessProductID
            || id == TermexPurchaseCatalog.trialProductID
            || TermexPurchaseCatalog.legacySubscriptionProductIDs.contains(id)
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified: throw StoreError.verificationFailed
        case .verified(let safe): return safe
        }
    }

    private func syncSSHConnectionPolicy() {
        let allowsConnections = !isDemoMode
        Task { await SSHTransportAdapter.live.setNetworkPolicy(allowsConnections) }
    }

    nonisolated static func isDemoModeEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: demoModeDefaultsKey) != nil {
            return defaults.bool(forKey: demoModeDefaultsKey)
        }
        return defaults.bool(forKey: legacyDemoModeDefaultsKey)
    }
}

enum StoreError: LocalizedError {
    case verificationFailed
    case productNotFound

    var errorDescription: String? {
        switch self {
        case .verificationFailed: return "Transaction verification failed"
        case .productNotFound: return "Product not found"
        }
    }
}
