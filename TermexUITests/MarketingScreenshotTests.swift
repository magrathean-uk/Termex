import Foundation
import XCTest

@MainActor
final class MarketingScreenshotTests: XCTestCase {
    private static let fakeSharedServersArgument = "-TERMEX_UI_TEST_FAKE_SHARED_SERVERS"
    private static let seededTransfersArgument = "-TERMEX_UI_TEST_SEED_TRANSFERS"
    // Demo identity for the App Store set: the UI tests' throwaway ed25519 key
    // (shown under a demo name) and a certificate for it from a throwaway CA made
    // for these screenshots. Neither is trusted anywhere.
    private static let demoKeyName = "demo-ed25519"
    private static let demoKeyText = TermexUITests.fixtureKeyText
    private static let demoCertificateName = "demo-ed25519-cert"
    private static let demoCertificateText = "ssh-ed25519-cert-v01@openssh.com AAAAIHNzaC1lZDI1NTE5LWNlcnQtdjAxQG9wZW5zc2guY29tAAAAID7/7kaFxEJjm85OLYinL1ajxoSqDS89nKv3So7Rwx+RAAAAIKxqFQmZhNykkCey39GrdGzlc5Lc5VZX+q6HY3CsczW0AAAAAAAAAAAAAAABAAAACGRlbW8ta2V5AAAACAAAAARkZW1vAAAAAAAAAAD//////////wAAAAAAAACCAAAAFXBlcm1pdC1YMTEtZm9yd2FyZGluZwAAAAAAAAAXcGVybWl0LWFnZW50LWZvcndhcmRpbmcAAAAAAAAAFnBlcm1pdC1wb3J0LWZvcndhcmRpbmcAAAAAAAAACnBlcm1pdC1wdHkAAAAAAAAADnBlcm1pdC11c2VyLXJjAAAAAAAAAAAAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIMxvH8wU6Ts2dfh1Q+9KfyWOdB5o9b08uY8lQ+N5bNwLAAAAUwAAAAtzc2gtZWQyNTUxOQAAAEDE4xa5/3BdOI2P0Hapmrr8kmH9AuXB4v4akUaTqzhE1Dt0bjny73+BnGzMQh1vwbF32AKe2nMdWL4R4IhL8qwJ termex-ui-test"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testMarketingScreenshots() throws {
        let outputDirectory = try screenshotDirectory()
        let app = configuredApp()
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

        openRootButton(label: "Workspace", in: rootApp)
        waitFor(rootApp.buttons["workspace.addSessionToolbar"], timeout: 10)
        try saveScreenshot(named: "05-workspace", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        // Shared Servers lives in the toolbar Add menu since the dashboard redesign (#71).
        tap(rootApp.buttons["root.addMenu"].firstMatch)
        tap(rootApp.buttons["root.sharedServers"].firstMatch)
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

    func testOutputRootMustBeNamedExplicitly() {
        XCTAssertNil(Self.outputRoot(from: nil))
        XCTAssertNil(Self.outputRoot(from: ""))
        XCTAssertEqual(Self.outputRoot(from: "/tmp/termex-shots")?.path, "/tmp/termex-shots")
    }

    /// App Store set for 2027.1.0: eight shots on demo data only, with a
    /// scripted shell session on the on-device demo server. Runs only when
    /// TERMEX_ASC_SCREENSHOT_DIR is set (see scripts/capture_asc_screenshots.sh).
    @MainActor
    func testAppStoreScreenshots() throws {
        guard let outputRoot = Self.outputRoot(from: ProcessInfo.processInfo.environment["TERMEX_ASC_SCREENSHOT_DIR"]) else {
            throw XCTSkip("Set TERMEX_ASC_SCREENSHOT_DIR to capture the App Store set.")
        }
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let outputDirectory = outputRoot.appendingPathComponent(family, isDirectory: true)
        try resetOutputDirectory(outputDirectory)
        XCUIDevice.shared.orientation = .portrait

        // Server setup, keys and tmux: onboarding with demo values only. The
        // direct-import hook occasionally does not reach a fresh launch (the
        // Files picker opens instead), so relaunch and try again.
        var app = XCUIApplication()
        var imported = false
        for _ in 0..<3 where !imported {
            app = configuredApp()
            app.launchArguments += ["-TERMEX_UI_TEST_DIRECT_IMPORT"]
            app.launchEnvironment["TERMEX_UI_TEST_KEY_NAME"] = Self.demoKeyName
            app.launchEnvironment["TERMEX_UI_TEST_KEY_TEXT"] = Self.demoKeyText
            app.launchEnvironment["TERMEX_UI_TEST_CERT_NAME"] = Self.demoCertificateName
            app.launchEnvironment["TERMEX_UI_TEST_CERT_TEXT"] = Self.demoCertificateText
            app.launch()
            tap(app.buttons["onboarding.startSetup"])
            fillConnectionFields(in: app)
            scrollToTop(of: formContainer(in: app))
            settleAboveOnboardingFooter(
                [app.descendants(matching: .any).matching(identifier: "onboarding.section.jumpHost").firstMatch],
                in: app
            )
            try saveScreenshot(named: "04-setup-ssh-server", to: outputDirectory)

            selectKeyAuthMode(in: app)
            imported = importDemoIdentity(
                using: app.buttons["onboarding.importKey.destination"],
                expecting: Self.demoKeyName,
                in: app
            ) && importDemoIdentity(
                using: app.buttons["onboarding.importCertificate.destination"],
                expecting: Self.demoCertificateName,
                in: app
            )
            if !imported {
                app.terminate()
            }
        }
        XCTAssertTrue(imported, "Demo key and certificate were not imported")
        let importCertificate = app.buttons["onboarding.importCertificate.destination"]
        scrollToTop(of: formContainer(in: app))
        settleAboveOnboardingFooter(
            [
                importedRow(named: Self.demoCertificateName, in: app),
                importCertificate
            ],
            in: app
        )
        try saveScreenshot(named: "05-keys-certificates-auth", to: outputDirectory)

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
        // iPhone fits a narrow session; the iPad terminal has room for wider output.
        let commands = family == "ipad"
            ? ["uptime", "df -h", "free -h", "ps", "ls -lh", "tmux ls", "top"]
            : ["uptime", "df -h", "ls -lh", "tmux ls"]
        for command in commands {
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

        // tmux: the seeded staging server keeps one persistent tmux session.
        let stagingEdit = rootApp.buttons["root.server.Staging (via Demo Server).edit"]
        scrollToRootRow(stagingEdit, in: rootApp)
        tap(stagingEdit)
        let editBar = rootApp.navigationBars.containing(.button, identifier: "editServer.save").firstMatch
        waitFor(editBar, timeout: 10)
        // The sheet covers the middle of the screen, so drags there scroll its form.
        let tmuxHeader = rootApp.staticTexts["Persistent tmux Session"]
        for _ in 0..<15 where !(tmuxHeader.exists && tmuxHeader.isHittable) {
            rootApp.swipeUp()
        }
        // Rest the section header just under the navigation bar, so no row is cut
        // in half beneath it.
        align(tmuxHeader, toMinY: editBar.frame.maxY + 10, scrolling: rootApp)
        // Fill the startup environment below with demo values so no section shows
        // an empty editor; Cancel discards them afterwards.
        let environment = rootApp.textViews["editServer.environment"]
        if environment.exists {
            environment.tap()
            rootApp.typeText("LANG=en_GB.UTF-8\nEDITOR=vim")
            let keyboardDone = rootApp.buttons["editServer.keyboardDone"]
            if keyboardDone.waitForExistence(timeout: 2), keyboardDone.isHittable {
                keyboardDone.tap()
            }
            // Typing scrolls the editor into view; drag slowly back to the header.
            for _ in 0..<8 where !(tmuxHeader.exists && tmuxHeader.isHittable) {
                let start = rootApp.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                start.press(
                    forDuration: 0.1,
                    thenDragTo: start.withOffset(CGVector(dx: 0, dy: 250)),
                    withVelocity: .slow,
                    thenHoldForDuration: 0.3
                )
            }
            align(tmuxHeader, toMinY: editBar.frame.maxY + 10, scrolling: rootApp)
        }
        XCTAssertEqual(rootApp.switches["editServer.tmux.enabled"].value as? String, "1")
        try saveScreenshot(named: "03-tmux-session-resume", to: outputDirectory)
        tap(editBar.buttons["Cancel"])
        let discardChanges = rootApp.buttons["Discard Changes"].firstMatch
        if discardChanges.waitForExistence(timeout: 2) {
            tap(discardChanges)
        }

        let workspaceRow = rootApp.buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Demo Workspace"))
            .firstMatch
        scrollToRootRow(workspaceRow, in: rootApp)
        tap(workspaceRow)
        waitFor(rootApp.buttons["workspace.snippets"], timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        try saveScreenshot(named: "06-multi-terminal-workspace", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        // Shared Servers lives in the toolbar Add menu since the dashboard redesign (#71).
        tap(rootApp.buttons["root.addMenu"].firstMatch)
        tap(rootApp.buttons["root.sharedServers"].firstMatch)
        waitFor(rootApp.navigationBars["Shared Servers"], timeout: 10)
        try saveScreenshot(named: "07-shared-servers", to: outputDirectory)
        dismissTopScreen(in: rootApp)

        openRootElement(identifier: "root.settings", in: rootApp)
        waitFor(rootApp.staticTexts["Terminal Preview"], timeout: 10)
        try saveScreenshot(named: "08-terminal-settings", to: outputDirectory)
    }

    /// Scrolls the onboarding form so the first candidate row that fits ends just
    /// above the pinned footer, so no row is cut in half at the footer's edge. A
    /// candidate that would need more than `maxScroll` points is skipped, which
    /// keeps the step title on screen.
    private func settleAboveOnboardingFooter(
        _ candidates: [XCUIElement],
        maxScroll: CGFloat = 56,
        in app: XCUIApplication
    ) {
        let primary = app.buttons.matching(
            NSPredicate(format: "identifier IN %@", ["onboarding.connection.continue", "onboarding.createServer"])
        ).firstMatch
        guard primary.waitForExistence(timeout: 5) else { return }
        let footerTop = primary.frame.minY - 12
        guard let row = candidates.first(where: { candidate in
            guard candidate.exists else { return false }
            let delta = candidate.frame.maxY - (footerTop - 4)
            return delta <= maxScroll
        }) else { return }
        let form = formContainer(in: app)
        // A slow drag that holds at the end moves the content by the drag distance
        // less the scroll view's small start threshold; correct once more after measuring.
        for _ in 0..<3 {
            let delta = row.frame.maxY - (footerTop - 4)
            if delta <= 2 { break }
            let start = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = start.withOffset(CGVector(dx: 0, dy: -(delta + 10)))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        }
    }

    /// Taps an import button (direct import in UI tests) and waits for the demo
    /// item. If the Files picker opens instead, closes it and reports failure.
    private func importDemoIdentity(using button: XCUIElement, expecting name: String, in app: XCUIApplication) -> Bool {
        let row = importedRow(named: name, in: app)
        scrollToElement(button, in: app)
        dismissPopoverIfPresent(in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        tap(button)
        if row.waitForExistence(timeout: 5) {
            return true
        }
        for title in ["Cancel", "Close"] where app.buttons[title].exists {
            app.buttons[title].firstMatch.tap()
        }
        dismissPopoverIfPresent(in: app)
        return false
    }

    /// On iPad, a text field can leave a system suggestion popover open; it dims
    /// the app's tint and swallows the next tap. Tapping its dismiss region closes it.
    private func dismissPopoverIfPresent(in app: XCUIApplication) {
        let region = app.otherElements["PopoverDismissRegion"].firstMatch
        guard region.exists else { return }
        region.tap()
        _ = region.waitForNonExistence(timeout: 2)
    }

    /// Scrolls `container` with slow, held drags until `element` starts at `target`.
    private func align(_ element: XCUIElement, toMinY target: CGFloat, scrolling container: XCUIElement) {
        for _ in 0..<4 {
            // A nudge can carry the element just past the clipped top edge; drag back down to find it again.
            guard element.waitForExistence(timeout: 1) else {
                let back = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                back.press(
                    forDuration: 0.1,
                    thenDragTo: back.withOffset(CGVector(dx: 0, dy: 60)),
                    withVelocity: .slow,
                    thenHoldForDuration: 0.4
                )
                continue
            }
            let delta = element.frame.minY - target
            if abs(delta) <= 3 { return }
            // The scroll view only starts tracking after a few points of movement.
            let slop: CGFloat = delta > 0 ? 10 : -10
            let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            let end = start.withOffset(CGVector(dx: 0, dy: -(delta + slop)))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        }
    }

    private func importedRow(named name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", name + ","))
            .firstMatch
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
            "-TERMEX_UI_TEST_CAPTURE",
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
            "-TERMEX_UI_TEST_CAPTURE",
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
        guard let artifactRoot = Self.outputRoot(from: ProcessInfo.processInfo.environment["TERMEX_SCREENSHOT_DIR"]) else {
            throw XCTSkip("Set TEST_RUNNER_TERMEX_SCREENSHOT_DIR to a folder that may be emptied.")
        }
        return artifactRoot.appendingPathComponent(family, isDirectory: true)
    }

    /// The folder is emptied before the first picture, so it must be named explicitly:
    /// an empty value would otherwise resolve to the current directory.
    private static func outputRoot(from path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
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
