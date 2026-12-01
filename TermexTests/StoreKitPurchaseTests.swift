import StoreKit
import StoreKitTest
import XCTest
@testable import Termex

@MainActor
final class StoreKitPurchaseTests: XCTestCase {
    private func makeSession() throws -> SKTestSession {
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.storefront = "USA"
        addTeardownBlock { session.clearTransactions() }
        return session
    }

    func testCatalogContainsOnlyOneTimeUnlockAndFreeTrial() async throws {
        _ = try makeSession()
        let products = try await Product.products(for: [
            TermexPurchaseCatalog.fullAccessProductID, TermexPurchaseCatalog.trialProductID
        ])
        XCTAssertEqual(Set(products.map(\.id)), [TermexPurchaseCatalog.fullAccessProductID, TermexPurchaseCatalog.trialProductID])
        XCTAssertTrue(products.allSatisfy { $0.type == .nonConsumable && $0.subscription == nil })
        XCTAssertEqual(products.first { $0.id == TermexPurchaseCatalog.fullAccessProductID }?.price, Decimal(string: "9.99"))
        XCTAssertEqual(products.first { $0.id == TermexPurchaseCatalog.trialProductID }?.price, 0)
    }

    func testVerifiedPurchaseAndRefundUpdateManager() async throws {
        let session = try makeSession()
        let transaction = try await session.buyProduct(identifier: TermexPurchaseCatalog.fullAccessProductID, options: [])
        XCTAssertEqual(transaction.environment, .xcode)
        XCTAssertNil(transaction.expirationDate)
        await transaction.finish()
        try await assertAppSeesLocalTransaction(transaction)
        await SubscriptionManager.shared.updateSubscriptionStatus()
        XCTAssertEqual(SubscriptionManager.shared.status, .unlocked)
        try session.refundTransaction(identifier: UInt(transaction.id))
        // StoreKit publishes revocation asynchronously after the test server accepts the refund.
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        repeat {
            await SubscriptionManager.shared.updateSubscriptionStatus()
            if SubscriptionManager.shared.status == .inactive { break }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        XCTAssertEqual(SubscriptionManager.shared.status, .inactive)
    }

    func testExpiredTrialCannotRestartAfterLocalPurchaseDataIsDeleted() async throws {
        let session = try makeSession()
        let originalDate = Date().addingTimeInterval(-8 * 24 * 60 * 60)
        let transaction = try await session.buyProduct(
            identifier: TermexPurchaseCatalog.trialProductID,
            options: [.purchaseDate(originalDate)]
        )
        XCTAssertEqual(transaction.environment, .xcode)
        XCTAssertLessThan(transaction.originalPurchaseDate.addingTimeInterval(TermexPurchaseCatalog.trialDuration), Date())
        await transaction.finish()
        try await assertAppSeesLocalTransaction(transaction)

        // Model the purchase state lost on reinstall. The Apple transaction
        // survives independently of app preferences, and a fresh manager must
        // recover the used-trial state from that history without granting access.
        UserDefaults.standard.removeObject(forKey: SubscriptionManager.entitlementCacheKey)
        UserDefaults.standard.removeObject(forKey: SubscriptionManager.trialClaimedKey)
        let freshManager = SubscriptionManager()
        XCTAssertFalse(freshManager.hasClaimedTrial)
        await freshManager.updateSubscriptionStatus()
        XCTAssertEqual(freshManager.status, .inactive)
        XCTAssertTrue(freshManager.hasClaimedTrial)
        XCTAssertFalse(freshManager.canStartTrial)
        guard freshManager.hasClaimedTrial else { return }

        await freshManager.restorePurchases()
        XCTAssertEqual(freshManager.status, .inactive)
        XCTAssertFalse(freshManager.canStartTrial)
        await freshManager.loadProducts()
        let started = await freshManager.startTrial()
        XCTAssertFalse(started)
        XCTAssertEqual(session.allTransactions().count, 1)
    }

    func testTrialKeepsOriginalEndDateAcrossEntitlementRefresh() async throws {
        let session = try makeSession()
        let transaction = try await session.buyProduct(identifier: TermexPurchaseCatalog.trialProductID, options: [])
        XCTAssertEqual(transaction.environment, .xcode)
        let endDate = transaction.originalPurchaseDate.addingTimeInterval(TermexPurchaseCatalog.trialDuration)
        await transaction.finish()
        try await assertAppSeesLocalTransaction(transaction)
        await SubscriptionManager.shared.updateSubscriptionStatus()
        XCTAssertEqual(SubscriptionManager.shared.status, .trial(endDate: endDate))
        XCTAssertFalse(SubscriptionManager.shared.canStartTrial)
        // Do not fall through to an Apple-account sign-in if the local StoreKit
        // environment failed to bind to this app on a fresh simulator.
        guard SubscriptionManager.shared.status == .trial(endDate: endDate) else { return }
        await SubscriptionManager.shared.restorePurchases()
        XCTAssertEqual(SubscriptionManager.shared.status, .trial(endDate: endDate))
    }

    private func assertAppSeesLocalTransaction(_ expected: Transaction) async throws {
        var found: Transaction?
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.id == expected.id {
                found = transaction
                break
            }
        }
        let transaction = try XCTUnwrap(found, "StoreKit setup failed: the app cannot see the Xcode test transaction in its entitlement history")
        XCTAssertEqual(transaction.environment, .xcode, "The app must read the Xcode StoreKit environment")
    }
}
