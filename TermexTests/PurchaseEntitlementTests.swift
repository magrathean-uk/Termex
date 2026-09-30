import XCTest
@testable import Termex

final class PurchaseEntitlementTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func resolve(
        _ id: String,
        now: Date? = nil,
        expiration: Date? = nil,
        revoked: Bool = false,
        upgraded: Bool = false,
        introductory: Bool = false
    ) -> PurchaseEntitlement {
        .resolve(productID: id, originalPurchaseDate: start, expirationDate: expiration,
                 isRevoked: revoked, isUpgraded: upgraded, isIntroductoryOffer: introductory,
                 now: now ?? start)
    }

    func testPermanentPurchaseNeedsNoExpirationAndUnlocksAllFeatures() {
        let access = resolve(TermexPurchaseCatalog.fullAccessProductID)
        XCTAssertEqual(access, .unlocked)
        XCTAssertTrue(access.hasAccess(at: start.addingTimeInterval(10 * 365 * 24 * 60 * 60)))
        for feature in PremiumFeature.allCases {
            XCTAssertTrue(FreemiumPolicy.isEntitled(to: feature, isPro: access.hasAccess(at: start)))
        }
        XCTAssertTrue(FreemiumPolicy.canAddServer(isPro: access.hasAccess(at: start), currentServerCount: 10_000))
    }

    func testTrialUnlocksEntireAppForExactlySevenDays() {
        let end = start.addingTimeInterval(7 * 24 * 60 * 60)
        let access = resolve(TermexPurchaseCatalog.trialProductID)
        XCTAssertEqual(access, .trial(endDate: end))
        XCTAssertTrue(access.hasAccess(at: end.addingTimeInterval(-1)))
        XCTAssertFalse(access.hasAccess(at: end))
        XCTAssertEqual(resolve(TermexPurchaseCatalog.trialProductID, now: end), .inactive)
        for feature in PremiumFeature.allCases {
            XCTAssertTrue(FreemiumPolicy.isEntitled(to: feature, isPro: access.hasAccess(at: start)))
            XCTAssertFalse(FreemiumPolicy.isEntitled(to: feature, isPro: access.hasAccess(at: end)))
        }
    }

    func testRestoreUsesOriginalTrialDateAndCannotRestartExpiredTrial() {
        let sixDaysLater = start.addingTimeInterval(6 * 24 * 60 * 60)
        XCTAssertEqual(resolve(TermexPurchaseCatalog.trialProductID, now: sixDaysLater),
                       .trial(endDate: start.addingTimeInterval(TermexPurchaseCatalog.trialDuration)))
        XCTAssertEqual(resolve(TermexPurchaseCatalog.trialProductID,
                               now: start.addingTimeInterval(8 * 24 * 60 * 60)), .inactive)
    }

    func testRevocationAndUpgradeDoNotGrantAccess() {
        for id in [TermexPurchaseCatalog.fullAccessProductID, TermexPurchaseCatalog.trialProductID, "03", "04"] {
            XCTAssertEqual(resolve(id, expiration: start.addingTimeInterval(60), revoked: true), .inactive)
            XCTAssertEqual(resolve(id, expiration: start.addingTimeInterval(60), upgraded: true), .inactive)
        }
    }

    func testLegacySubscriptionsRemainValidOnlyUntilTheirExpiration() {
        let end = start.addingTimeInterval(365 * 24 * 60 * 60)
        for id in TermexPurchaseCatalog.legacySubscriptionProductIDs {
            XCTAssertEqual(resolve(id, expiration: end), .active(renewalDate: end))
            XCTAssertEqual(resolve(id, now: end, expiration: end), .inactive)
            XCTAssertEqual(resolve(id), .inactive)
        }
        XCTAssertEqual(resolve("03", expiration: end, introductory: true), .trial(endDate: end))
    }

    func testUnknownProductCannotGrantAccess() {
        XCTAssertEqual(resolve("unrelated", expiration: start.addingTimeInterval(60)), .inactive)
    }

    func testPermanentUnlockWinsRegardlessOfTransactionOrder() {
        let trial = resolve(TermexPurchaseCatalog.trialProductID)
        let subscription = resolve("03", expiration: start.addingTimeInterval(60))
        XCTAssertEqual(trial.preferred(over: .unlocked), .unlocked)
        XCTAssertEqual(PurchaseEntitlement.unlocked.preferred(over: trial), .unlocked)
        XCTAssertEqual(subscription.preferred(over: .unlocked), .unlocked)
        XCTAssertEqual(trial.preferred(over: subscription), subscription)
        XCTAssertEqual(subscription.preferred(over: trial), subscription)
    }

    func testCachedTrialRetainsExpiryAndInvalidLegacyCacheCannotGrantAccess() throws {
        let trial = resolve(TermexPurchaseCatalog.trialProductID)
        let decoded = try JSONDecoder().decode(PurchaseEntitlement.self, from: JSONEncoder().encode(trial))
        XCTAssertEqual(decoded, trial)
        XCTAssertFalse(decoded.hasAccess(at: start.addingTimeInterval(TermexPurchaseCatalog.trialDuration)))
        XCTAssertFalse(PurchaseEntitlement.active(renewalDate: nil).hasAccess(at: start))
    }
}
