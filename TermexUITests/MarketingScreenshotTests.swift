import Foundation
import XCTest

@MainActor
final class MarketingScreenshotTests: XCTestCase {
    private static let fakeSharedServersArgument = "-TERMEX_UI_TEST_FAKE_SHARED_SERVERS"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testMarketingScreenshots() throws {
        let app = configuredApp()
        let outputDirectory = try screenshotDirectory()
        try resetOutputDirectory(outputDirectory)

        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment["TERMEX_UI_TEST_SEED_TRANSFERS"] = "1"
        app.launch()

        waitFor(app.buttons["onboarding.startSetup"], timeout: 10)
        try saveScreenshot(named: "01-onboarding-welcome", to: outputDirectory)

        tap(app.buttons["onboarding.demoMode"])
        tap(app.buttons["onboarding.startSetup"])

        fillConnectionFields(in: app)

        waitFor(app.staticTexts["Access"], timeout: 10)
        selectKeyAuthMode(in: app)
        scrollToElement(app.buttons["Import Key"], in: app)
        try saveScreenshot(named: "02-onboarding-server", to: outputDirectory)

        let passwordButton = app.segmentedControls.buttons["Password"]
        tap(passwordButton)
        let passwordField = app.secureTextFields["Enter password"]
        waitFor(passwordField, timeout: 10)
        passwordField.tap()
        app.typeText("demo-secret")
        let doneButton = app.buttons["onboarding.keyboardDone"]
        if doneButton.waitForExistence(timeout: 2), doneButton.isHittable {
            doneButton.tap()
        }
        tap(app.buttons["onboarding.connection.continue"])
        waitFor(app.staticTexts["Finish"], timeout: 10)
        try saveScreenshot(named: "03-onboarding-finish", to: outputDirectory)

        app.terminate()
        let rootApp = configuredRootApp()
        rootApp.launch()
        XCTAssertTrue(
            rootApp.navigationBars["Termex"].waitForExistence(timeout: 10)
                || rootApp.buttons["root.addMenu"].waitForExistence(timeout: 10)
        )

        openRootButton(label: "Demo Terminal", in: rootApp)
        XCTAssertTrue(
            rootApp.navigationBars["Demo Terminal"].waitForExistence(timeout: 10)
                || rootApp.otherElements["demoTerminal.screen"].waitForExistence(timeout: 10)
        )
        try saveScreenshot(named: "04-demo-terminal", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootButton(label: "Multi-Terminal", in: rootApp)
        waitFor(rootApp.navigationBars["Workspace"], timeout: 10)
        try saveScreenshot(named: "05-workspace", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootButton(label: "Shared Servers", in: rootApp)
        waitFor(rootApp.navigationBars["Shared Servers"], timeout: 10)
        waitFor(rootApp.staticTexts["Demo Bastion"], timeout: 10)
        try saveScreenshot(named: "06-shared-servers", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootButton(label: "Settings", in: rootApp)
        waitFor(rootApp.navigationBars["Settings"], timeout: 10)
        try saveScreenshot(named: "07-settings", to: outputDirectory)

        openSettingsRow(identifier: "settings.diagnostics", in: rootApp)
        waitFor(rootApp.navigationBars["Diagnostics"], timeout: 10)
        try saveScreenshot(named: "08-diagnostics", to: outputDirectory)

        dismissTopScreen(in: rootApp)
        dismissTopScreen(in: rootApp)
        tap(rootApp.buttons["transfers.toolbarBadge"])
        waitFor(rootApp.navigationBars["Transfers"], timeout: 10)
        try saveScreenshot(named: "09-transfers", to: outputDirectory)

    }

    private func configuredApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-TERMEX_UI_TESTING",
            "-TERMEX_UI_TEST_RESET",
            "-TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT",
            "-ApplePersistenceIgnoreState",
            "YES",
            Self.fakeSharedServersArgument
        ]
        return app
    }

    private func configuredRootApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-TERMEX_UI_TESTING",
            "-TERMEX_UI_TEST_RESET",
            "-TERMEX_UI_TEST_DEMO_ROOT",
            "-TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT",
            "-ApplePersistenceIgnoreState",
            "YES",
            Self.fakeSharedServersArgument
        ]
        app.launchEnvironment["TERMEX_UI_TEST_SEED_TRANSFERS"] = "1"
        return app
    }

    private func screenshotDirectory() throws -> URL {
        guard let homePath = ProcessInfo.processInfo.environment["HOME"], !homePath.isEmpty else {
            throw NSError(domain: "TermexMarketingScreenshots", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing HOME environment variable."
            ])
        }

        let home = URL(fileURLWithPath: homePath)
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "iPad13" : "iPhone17ProMax"
        return home
            .appendingPathComponent("Desktop", isDirectory: true)
            .appendingPathComponent("TermexScreenshots", isDirectory: true)
            .appendingPathComponent(family, isDirectory: true)
    }

    private func resetOutputDirectory(_ directory: URL) throws {
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func saveScreenshot(named name: String, to directory: URL) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let destination = directory.appendingPathComponent(name).appendingPathExtension("png")
        try screenshot.pngRepresentation.write(to: destination, options: .atomic)
    }

    private func waitFor(_ element: XCUIElement, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Element did not appear: \(element)", file: file, line: line)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Element did not appear: \(element)", file: file, line: line)
        let deadline = Date().addingTimeInterval(5)
        while !element.isHittable && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        if element.isHittable {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func selectKeyAuthMode(in app: XCUIApplication) {
        let segmentedControl = app.segmentedControls.firstMatch
        waitFor(segmentedControl, timeout: 10)
        let keyButton = segmentedControl.buttons["Key"]
        tap(keyButton)
    }

    private func openRootButton(label: String, in app: XCUIApplication) {
        scrollToButton(label: label, in: app)
        tap(app.buttons[label])
    }

    private func openSettingsRow(identifier: String, in app: XCUIApplication) {
        let target = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        scrollToElement(target, in: app)
        tap(target)
    }

    private func fillConnectionFields(in app: XCUIApplication) {
        tap(app.textFields["onboarding.connection.name"])
        app.typeText("Demo Server")

        tap(app.textFields["onboarding.connection.host"])
        app.typeText("demo.termex.local")

        tap(app.textFields["onboarding.connection.port"])
        app.typeText("22")

        tap(app.textFields["onboarding.connection.username"])
        app.typeText("demo")

        let doneButton = app.buttons["onboarding.keyboardDone"]
        if doneButton.waitForExistence(timeout: 2), doneButton.isHittable {
            doneButton.tap()
        }
    }

    private func dismissTopScreen(in app: XCUIApplication) {
        let doneButton = app.buttons["Done"]
        if doneButton.exists {
            doneButton.tap()
            return
        }

        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        if backButton.exists {
            backButton.tap()
        }
    }

    private func scrollToButton(label: String, in app: XCUIApplication) {
        let button = app.buttons[label]
        if button.isHittable {
            return
        }

        scrollToElement(button, in: app)
    }

    private func scrollToElement(_ element: XCUIElement, in app: XCUIApplication) {
        if element.isHittable {
            return
        }

        let scrollables = [
            app.tables.firstMatch,
            app.collectionViews.firstMatch,
            app.scrollViews.firstMatch
        ].filter { $0.exists }

        for _ in 0..<10 {
            if element.isHittable {
                return
            }
            if let scrollable = scrollables.first {
                scrollable.swipeUp()
            } else {
                app.swipeUp()
            }
        }

        for _ in 0..<10 {
            if element.isHittable {
                return
            }
            if let scrollable = scrollables.first {
                scrollable.swipeDown()
            } else {
                app.swipeDown()
            }
        }

        XCTAssertTrue(element.waitForExistence(timeout: 5))
    }
}
