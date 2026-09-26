import XCTest

@MainActor
final class AppLockUITests: XCTestCase {
    func testEnabledLockCoversColdLaunch() {
        continueAfterFailure = false

        for startsAtRoot in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = [
                "-TERMEX_UI_TESTING",
                "-TERMEX_UI_TEST_RESET",
                "-TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT",
                "-appLockEnabled", "YES"
            ]
            if startsAtRoot {
                app.launchArguments.append("-TERMEX_UI_TEST_DEMO_ROOT")
            }
            app.launch()

            XCTAssertTrue(app.staticTexts["Termex Locked"].waitForExistence(timeout: 15))
            let unlock = app.buttons.matching(NSPredicate(format: "label IN %@", ["Unlock", "Unlocking"])).firstMatch
            XCTAssertTrue(unlock.waitForExistence(timeout: 5))
            XCTAssertTrue(app.frame.contains(unlock.frame), "Unlock must remain on screen at large text sizes")
            XCTAssertFalse(app.buttons["onboarding.startSetup"].isHittable)
            XCTAssertFalse(app.buttons["root.addMenu"].isHittable)
            app.terminate()
        }
    }
}
