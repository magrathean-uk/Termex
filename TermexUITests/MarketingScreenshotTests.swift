import Foundation
import XCTest

@MainActor
final class MarketingScreenshotTests: XCTestCase {
    private static let fakeSharedServersArgument = "-TERMEX_UI_TEST_FAKE_SHARED_SERVERS"
    private static let seededTransfersArgument = "-TERMEX_UI_TEST_SEED_TRANSFERS"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testMarketingScreenshots() throws {
        let app = configuredApp()
        let outputDirectory = try screenshotDirectory()
        try resetOutputDirectory(outputDirectory)

        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += [Self.seededTransfersArgument]
        app.launchEnvironment["TERMEX_UI_TEST_SEED_TRANSFERS"] = "1"
        app.launch()

        waitFor(app.buttons["onboarding.startSetup"], timeout: 10)
        try saveScreenshot(named: "01-onboarding-welcome", to: outputDirectory)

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
        waitFor(rootApp.buttons["root.server.Demo Server"], timeout: 10)
        try saveScreenshot(named: "10-server-list", to: outputDirectory)

        openRootButton(label: "Demo Terminal", in: rootApp)
        waitForAny(
            [
                rootApp.navigationBars["Demo Terminal"],
                rootApp.otherElements["demoTerminal.screen"],
                rootApp.buttons["BackButton"]
            ],
            timeout: 10
        )
        try saveScreenshot(named: "04-demo-terminal", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootButton(label: "Multi-Terminal", in: rootApp)
        waitFor(rootApp.buttons["workspace.addSessionToolbar"], timeout: 10)
        try saveScreenshot(named: "05-workspace", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootElement(identifier: "root.sharedServers", in: rootApp)
        waitForAny(
            [
                rootApp.navigationBars["Shared Servers"],
                rootApp.staticTexts["Nearby SSH Discovery"],
                rootApp.staticTexts["No Shared Servers Yet"],
                rootApp.buttons["Refresh"]
            ],
            timeout: 10
        )
        try saveScreenshot(named: "06-shared-servers", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootButton(label: "Settings", in: rootApp)
        waitFor(rootApp.staticTexts["Terminal Preview"], timeout: 10)
        try saveScreenshot(named: "07-settings", to: outputDirectory)

        openSettingsRow(identifier: "settings.diagnostics", in: rootApp)
        waitForAny(
            [
                rootApp.buttons["Share App Diagnostics"],
                rootApp.staticTexts["Diagnostics"],
                rootApp.buttons["Delete Local Diagnostics"]
            ],
            timeout: 10
        )
        try saveScreenshot(named: "08-diagnostics", to: outputDirectory)

        dismissTopScreen(in: rootApp)
        tap(rootApp.navigationBars["Settings"].buttons.element(boundBy: 0))
        tap(rootApp.buttons["transfers.toolbarBadge"])
        waitFor(rootApp.staticTexts["upload-demo.bin"], timeout: 10)
        try saveScreenshot(named: "09-transfers", to: outputDirectory)

        tap(rootApp.buttons["transfers.done"])
        openRootElement(identifier: "root.server.Demo Server", in: rootApp)
        tap(rootApp.buttons["terminal.more"])
        waitFor(rootApp.staticTexts["Terminal Actions"], timeout: 10)
        try saveScreenshot(named: "11-terminal-actions", to: outputDirectory)

        tap(rootApp.buttons["Command Palette"])
        waitFor(rootApp.navigationBars["Command Palette"], timeout: 10)
        try saveScreenshot(named: "12-command-palette", to: outputDirectory)

        tap(rootApp.navigationBars["Command Palette"].buttons["Done"])
        tap(rootApp.buttons["terminal.search"])
        waitFor(rootApp.navigationBars["Find"], timeout: 10)
        try saveScreenshot(named: "13-transcript-search", to: outputDirectory)
    }

    /// App Store set for 2027.1.0: eight shots on demo data only, with a
    /// scripted shell session on the on-device demo server. Runs only when
    /// TERMEX_ASC_SCREENSHOT_DIR is set (see scripts/capture_asc_screenshots.sh).
    @MainActor
    func testAppStoreScreenshots() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["TERMEX_ASC_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set TERMEX_ASC_SCREENSHOT_DIR to capture the App Store set.")
        }
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let outputDirectory = URL(fileURLWithPath: outputPath, isDirectory: true)
            .appendingPathComponent(family, isDirectory: true)
        try resetOutputDirectory(outputDirectory)
        XCUIDevice.shared.orientation = .portrait

        // Server setup, keys and tmux: onboarding with demo values only.
        let app = configuredApp()
        app.launch()
        tap(app.buttons["onboarding.startSetup"])
        fillConnectionFields(in: app)
        scrollToTop(of: formContainer(in: app))
        try saveScreenshot(named: "04-setup-ssh-server", to: outputDirectory)

        selectKeyAuthMode(in: app)
        scrollToElement(app.buttons["Import Key"], in: app)
        try saveScreenshot(named: "05-keys-certificates-auth", to: outputDirectory)

        tap(app.segmentedControls.buttons["Password"])
        let passwordField = app.secureTextFields["Enter password"]
        waitFor(passwordField, timeout: 10)
        passwordField.tap()
        app.typeText("demo-secret")
        let doneButton = app.buttons["onboarding.keyboardDone"]
        if doneButton.waitForExistence(timeout: 2), doneButton.isHittable {
            doneButton.tap()
        }
        tap(app.buttons["onboarding.connection.continue"])
        // iOS offers to save the typed demo password a few seconds later and the
        // offer can swallow the Continue tap; decline it and continue again if needed.
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 10) {
            notNow.tap()
        }
        if !app.staticTexts["Finish"].waitForExistence(timeout: 3) {
            tap(app.buttons["onboarding.connection.continue"])
            if notNow.waitForExistence(timeout: 5) {
                notNow.tap()
            }
        }
        waitFor(app.staticTexts["Finish"], timeout: 10)
        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        scrollToElement(tmuxSwitch, in: app)
        if tmuxSwitch.value as? String != "1" {
            // The switch control sits at the trailing edge of the form row.
            tmuxSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        scrollToTop(of: formContainer(in: app))
        try saveScreenshot(named: "03-tmux-session-resume", to: outputDirectory)
        app.terminate()

        // Terminal, transfers, workspace, sharing and settings: demo root.
        let rootApp = configuredRootApp()
        rootApp.launch()
        waitFor(rootApp.buttons["root.server.Demo Server"], timeout: 10)

        openRootElement(identifier: "root.server.Demo Server", in: rootApp)
        let terminal = rootApp.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch
        waitFor(terminal, timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        terminal.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        for command in ["uptime", "df -h", "ls -lh", "tmux ls"] {
            rootApp.typeText(command + "\n")
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        // A second tap on the terminal hands keyboard focus back, so the shot shows the whole screen.
        terminal.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        try saveScreenshot(named: "01-ssh-terminal", to: outputDirectory)
        tap(rootApp.buttons["terminal.disconnect"])
        waitFor(rootApp.buttons["root.server.Demo Server"], timeout: 10)

        tap(rootApp.buttons["transfers.toolbarBadge"])
        waitFor(rootApp.staticTexts["upload-demo.bin"], timeout: 10)
        try saveScreenshot(named: "02-sftp-file-transfers", to: outputDirectory)
        tap(rootApp.buttons["transfers.done"])

        let workspaceRow = rootApp.buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Demo Workspace"))
            .firstMatch
        scrollToRootRow(workspaceRow, in: rootApp)
        tap(workspaceRow)
        waitFor(rootApp.buttons["workspace.snippets"], timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        try saveScreenshot(named: "06-multi-terminal-workspace", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootElement(identifier: "root.sharedServers", in: rootApp)
        waitFor(rootApp.navigationBars["Shared Servers"], timeout: 10)
        try saveScreenshot(named: "07-shared-servers", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootElement(identifier: "root.settings", in: rootApp)
        waitFor(rootApp.staticTexts["Terminal Preview"], timeout: 10)
        try saveScreenshot(named: "08-terminal-settings", to: outputDirectory)
    }

    private func formContainer(in app: XCUIApplication) -> XCUIElement {
        let collection = app.collectionViews.firstMatch
        return collection.exists ? collection : app.scrollViews.firstMatch
    }

    private func scrollToTop(of container: XCUIElement) {
        guard container.exists else { return }
        for _ in 0..<6 {
            container.swipeDown()
        }
    }

    private func configuredApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-TERMEX_UI_TESTING",
            "-TERMEX_UI_TEST_RESET",
            "-TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT",
            "-ApplePersistenceIgnoreState",
            "YES",
            Self.fakeSharedServersArgument,
            Self.seededTransfersArgument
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
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "iPad13" : "iPhone17ProMax"
        let outputPath = ProcessInfo.processInfo.environment["TERMEX_SCREENSHOT_DIR"]
            ?? "/Users/bolyki/dev/source/Termex/artifacts/appstore-screens-v4/raw"
        let artifactRoot = URL(fileURLWithPath: outputPath, isDirectory: true)
        return artifactRoot.appendingPathComponent(family, isDirectory: true)
    }

    private func resetOutputDirectory(_ directory: URL) throws {
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func saveScreenshot(named name: String, to directory: URL) throws {
        // Let sheet presentations and terminal output settle before capture.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let screenshot = XCUIScreen.main.screenshot()
        let destination = directory.appendingPathComponent(name).appendingPathExtension("png")
        try screenshot.pngRepresentation.write(to: destination, options: .atomic)
    }

    private func waitFor(_ element: XCUIElement, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Element did not appear: \(element)", file: file, line: line)
    }

    private func waitForAny(_ elements: [XCUIElement], timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if elements.contains(where: { $0.exists }) {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("None of the expected elements appeared.", file: file, line: line)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Element did not appear: \(element)", file: file, line: line)
        let deadline = Date().addingTimeInterval(5)
        while !element.isHittable && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        if !element.isHittable {
            scrollToElement(element, in: XCUIApplication())
        }
        XCTAssertTrue(element.isHittable, "Element cannot be tapped: \(element)", file: file, line: line)
        element.tap()
    }

    private func selectKeyAuthMode(in app: XCUIApplication) {
        let segmentedControl = app.segmentedControls.firstMatch
        waitFor(segmentedControl, timeout: 10)
        let keyButton = segmentedControl.buttons["Key"]
        tap(keyButton)
    }

    private func openRootButton(label: String, in app: XCUIApplication) {
        let button = app.buttons[label]
        scrollToRootRow(button, in: app)
        tap(button)
    }

    private func openRootElement(identifier: String, in app: XCUIApplication) {
        let target = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        // Lazy list rows can be absent from the accessibility tree until scrolled in.
        scrollToRootRow(target, in: app)
        tap(target)
    }

    private func openSettingsRow(identifier: String, in app: XCUIApplication) {
        let target = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        scrollToElement(target, in: app)
        tap(target)
    }

    private func fillConnectionFields(in app: XCUIApplication) {
        for (identifier, value) in [
            ("onboarding.connection.name", "Demo Server"),
            ("onboarding.connection.host", "demo.termex.local"),
            ("onboarding.connection.port", "22"),
            ("onboarding.connection.username", "demo")
        ] {
            let field = app.textFields[identifier]
            waitFor(field, timeout: 10)
            // iOS can report a scrolled field as hittable behind the pinned CTA.
            // Bring its full frame above that bar before requesting keyboard focus.
            for _ in 0..<20 {
                let bottom = app.buttons["onboarding.connection.continue"].frame.minY
                if field.isHittable, field.frame.minY >= 100, field.frame.maxY < bottom - 8 {
                    break
                }
                scroll(formContainer(in: app), upward: field.frame.maxY >= bottom - 8)
            }
            tap(field)
            if field.value as? String != value {
                if let current = field.value as? String, current != field.placeholderValue {
                    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
                }
                field.typeText(value)
            }
            XCTAssertEqual(field.value as? String, value)
        }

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

        let backButtonLabels = ["Settings", "Termex", "Back"]
        for label in backButtonLabels {
            let backButton = app.navigationBars.buttons[label]
            if backButton.exists {
                backButton.tap()
                return
            }
        }

        let backButton = app.buttons["BackButton"]
        if backButton.exists {
            backButton.tap()
            return
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.06)).tap()
    }

    private func scrollToRootRow(_ row: XCUIElement, in app: XCUIApplication) {
        scrollToElement(row, in: app)
        // A list row can report itself hittable under the pinned navigation bar.
        let list = app.collectionViews.firstMatch
        let viewport = app.frame
        for _ in 0..<8 {
            let frame = row.frame
            if row.isHittable, frame.minY >= viewport.minY + 120, frame.maxY <= viewport.maxY - 90 {
                return
            }
            scroll(list.exists ? list : app, upward: frame.midY > viewport.midY)
        }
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

        for _ in 0..<4 {
            if element.isHittable {
                return
            }
            scroll(scrollables.first ?? app, upward: false)
        }

        for _ in 0..<30 {
            if element.isHittable {
                return
            }
            scroll(scrollables.first ?? app, upward: true)
        }

        for _ in 0..<30 {
            if element.isHittable {
                return
            }
            scroll(scrollables.first ?? app, upward: false)
        }

        XCTAssertTrue(element.isHittable, "Element stayed outside the tappable area: \(element)")
    }

    private func scroll(_ container: XCUIElement, upward: Bool) {
        if !XCUIApplication().buttons["onboarding.connection.continue"].exists {
            if upward {
                container.swipeUp()
            } else {
                container.swipeDown()
            }
            return
        }
        // Stay above pinned actions and the keyboard at accessibility text sizes.
        let top = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        let bottom = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        (upward ? bottom : top).press(forDuration: 0.05, thenDragTo: upward ? top : bottom)
    }
}
