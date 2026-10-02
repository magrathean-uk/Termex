import StoreKitTest
import XCTest

@MainActor
final class PaywallPurchaseUITests: XCTestCase {
    func testOneTimePriceTrialAndDismissal() throws {
        continueAfterFailure = false
        _ = try makeSession()
        let app = launchPaywall()
        let price = app.staticTexts["paywall.price"]
        XCTAssertEqual(price.label, "$9.99")
        let trial = app.buttons["paywall.startTrial"]
        XCTAssertTrue(trial.isHittable)
        // The trial terms must be readable without scrolling (App Review screenshot).
        XCTAssertTrue(app.staticTexts["paywall.trialTerms"].isHittable)
        XCTAssertTrue(app.staticTexts["paywall.title"].isHittable)
        XCTAssertTrue(app.buttons["paywall.close"].isHittable)
        XCTAssertFalse(app.buttons["Subscribe Now"].exists)
        XCTAssertFalse(app.segmentedControls["Plan"].exists)
        attachScreenshot(of: app, named: "Termex Full Access and Trial")
        let unlock = app.buttons["paywall.unlock"]
        XCTAssertTrue(unlock.isHittable)
        XCTAssertTrue(unlock.isEnabled)
        // The purchase area and close control stay visible when details scroll.
        app.swipeUp()
        XCTAssertTrue(price.isHittable)
        XCTAssertTrue(trial.isHittable)
        XCTAssertTrue(unlock.isHittable)
        let close = app.buttons["paywall.close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        waitForPaywallDismissal(in: app)
    }

    func testTrialButtonGrantsAccessAndRestoreKeepsExpiryAfterRelaunch() throws {
        continueAfterFailure = false
        _ = try makeSession()
        let app = launchPaywall()
        app.buttons["paywall.startTrial"].tap()
        waitForPaywallDismissal(in: app)
        openSettingsAfterOnboarding(in: app)
        assertPurchaseStatus("Trial", in: app)
        let originalExpiry = trialExpiry(in: app)
        XCTAssertNotNil(originalExpiry.rangeOfCharacter(from: .decimalDigits))
        attachScreenshot(of: app, named: "Seven-day trial active in Settings")

        // RESET clears the entitlement cache and used-trial flag, while StoreKit
        // keeps the purchase. Relaunch must recover access from that purchase.
        relaunchWithoutPaywall(app)
        openSettingsAfterOnboarding(in: app)
        assertPurchaseStatus("Trial", in: app)
        XCTAssertEqual(trialExpiry(in: app), originalExpiry)
        let restore = app.buttons["settings.restore"]
        XCTAssertTrue(scrollTo(restore, in: app))
        restore.tap()
        assertPurchaseStatus("Trial", in: app)
        XCTAssertEqual(trialExpiry(in: app), originalExpiry)

        let upgrade = app.buttons["settings.upgrade"]
        XCTAssertTrue(scrollTo(upgrade, in: app))
        upgrade.tap()
        XCTAssertTrue(app.staticTexts["paywall.trialStatus"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["paywall.featureReason"].exists)
        XCTAssertFalse(app.buttons["paywall.startTrial"].exists)
        XCTAssertTrue(app.buttons["paywall.unlock"].isHittable)
        attachScreenshot(of: app, named: "Active trial can upgrade without restarting trial")
    }

    func testUnlockButtonGrantsPermanentAccessAndRestoresAfterRelaunch() throws {
        continueAfterFailure = false
        _ = try makeSession()
        let app = launchPaywall()
        app.buttons["paywall.unlock"].tap()
        waitForPaywallDismissal(in: app)
        openSettingsAfterOnboarding(in: app)
        assertPurchaseStatus("Purchased — Full Access", in: app)
        attachScreenshot(of: app, named: "One-time Full Access purchase active in Settings")
        XCTAssertFalse(app.buttons["settings.upgrade"].exists)

        relaunchWithoutPaywall(app)
        openSettingsAfterOnboarding(in: app)
        assertPurchaseStatus("Purchased — Full Access", in: app)
        let restore = app.buttons["settings.restore"]
        XCTAssertTrue(scrollTo(restore, in: app))
        restore.tap()
        assertPurchaseStatus("Purchased — Full Access", in: app)
        XCTAssertFalse(app.buttons["settings.upgrade"].exists)
    }

    private func makeSession() throws -> SKTestSession {
        let configurationURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Termex/Resources/Products.storekit")
        let session = try SKTestSession(contentsOf: configurationURL)
        session.resetToDefaultState()
        session.clearTransactions()
        session.storefront = "USA"
        session.disableDialogs = true
        addTeardownBlock { session.clearTransactions() }
        return session
    }

    private func launchPaywall() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-TERMEX_UI_TESTING", "-TERMEX_UI_TEST_RESET",
                               "-TERMEX_UI_TEST_FORCE_FREE", "-TERMEX_UI_TEST_OPEN_PAYWALL"]
        app.launch()
        let price = app.staticTexts["paywall.price"]
        XCTAssertTrue(price.waitForExistence(timeout: 15))
        return app
    }

    private func relaunchWithoutPaywall(_ app: XCUIApplication) {
        app.terminate()
        app.launchArguments.removeAll { $0 == "-TERMEX_UI_TEST_OPEN_PAYWALL" }
        app.launch()
    }

    private func waitForPaywallDismissal(in app: XCUIApplication) {
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.staticTexts["paywall.title"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 15), .completed)
    }

    private func openSettingsAfterOnboarding(in app: XCUIApplication) {
        let addLater = app.buttons["onboarding.addLater"]
        XCTAssertTrue(addLater.waitForExistence(timeout: 10))
        addLater.tap()
        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))
        let settings = app.buttons["root.settings"]
        XCTAssertTrue(scrollTo(settings, in: app))
        settings.tap()
        XCTAssertTrue(app.staticTexts["settings.title"].waitForExistence(timeout: 5))
    }

    private func purchaseElement(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func assertPurchaseStatus(_ expected: String, in app: XCUIApplication) {
        let status = purchaseElement("settings.purchaseStatus", in: app)
        XCTAssertTrue(scrollTo(status, in: app))
        XCTAssertTrue(accessibilityText(of: status).contains(expected))
    }

    private func accessibilityText(of element: XCUIElement) -> String {
        ([element.label, element.value as? String ?? ""]
         + element.descendants(matching: .staticText).allElementsBoundByIndex.map(\.label))
            .joined(separator: " ")
    }

    private func trialExpiry(in app: XCUIApplication) -> String {
        let expiry = purchaseElement("settings.trialEndDate", in: app)
        XCTAssertTrue(scrollTo(expiry, in: app))
        return accessibilityText(of: expiry)
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<12 {
            if element.exists && element.isHittable { return true }
            app.swipeUp()
        }
        for _ in 0..<12 {
            if element.exists && element.isHittable { return true }
            app.swipeDown()
        }
        return element.exists && element.isHittable
    }

    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
