import XCTest
@testable import Termex

final class FreemiumPolicyTests: XCTestCase {
    func testProUnlocksEveryFeature() {
        for feature in PremiumFeature.allCases {
            XCTAssertTrue(FreemiumPolicy.isEntitled(to: feature, isPro: true), "\(feature) should be unlocked for Pro")
        }
    }

    func testFreeTierLocksEveryPremiumFeature() {
        for feature in PremiumFeature.allCases {
            XCTAssertFalse(FreemiumPolicy.isEntitled(to: feature, isPro: false), "\(feature) should be locked on free tier")
        }
    }

    func testFreeTierAllowsServersUpToLimit() {
        XCTAssertTrue(FreemiumPolicy.canAddServer(isPro: false, currentServerCount: 0))
        XCTAssertTrue(FreemiumPolicy.canAddServer(isPro: false, currentServerCount: FreemiumPolicy.freeServerLimit - 1))
        XCTAssertFalse(FreemiumPolicy.canAddServer(isPro: false, currentServerCount: FreemiumPolicy.freeServerLimit))
        XCTAssertFalse(FreemiumPolicy.canAddServer(isPro: false, currentServerCount: FreemiumPolicy.freeServerLimit + 5))
    }

    func testProHasNoServerLimit() {
        XCTAssertTrue(FreemiumPolicy.canAddServer(isPro: true, currentServerCount: FreemiumPolicy.freeServerLimit))
        XCTAssertTrue(FreemiumPolicy.canAddServer(isPro: true, currentServerCount: 10_000))
    }

    func testEveryFeatureHasUpgradeCopy() {
        for feature in PremiumFeature.allCases {
            XCTAssertFalse(feature.title.isEmpty)
            XCTAssertFalse(feature.upgradeReason.isEmpty)
        }
    }
}
