import XCTest

final class TermexUITests: XCTestCase {
    private let runtimeConfigPath = "/tmp/termex-ui-test-config.plist"
    private let fixtureKeyName = "test_id_ed25519"
    private let fixtureKeyText = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
    QyNTUxOQAAACD4FkGeg+txkd9tkY15eybq1CyZ0Y3tNn1tjeuHJbfIkAAAAKBxuGwHcbhs
    BwAAAAtzc2gtZWQyNTUxOQAAACD4FkGeg+txkd9tkY15eybq1CyZ0Y3tNn1tjeuHJbfIkA
    AAAECOF5J9B7Ll+UgreUnouRfLZRivHyILlRGYSKtRzSi9NfgWQZ6D63GR322RjXl7JurU
    LJnRje02fW2N64clt8iQAAAAF2JvbHlraUBib2x5a2ktbWFjLmxvY2FsAQIDBAUG
    -----END OPENSSH PRIVATE KEY-----
    """

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testOnboardingImportsKeyInlineAndReachesReview() throws {
        let app = configuredApp()
        let keyName = configuredKeyName()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: "UITest Server",
            host: "example.invalid",
            port: "2222",
            username: "termex"
        )

        app.buttons["onboarding.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.staticTexts[keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        XCTAssertTrue(app.staticTexts["Server Summary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UITest Server"].exists)
    }

    @MainActor
    func testOnboardingImportKeyPresentsDocumentPicker() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: "UITest Picker",
            host: "example.invalid",
            port: "2222",
            username: "termex"
        )

        app.buttons["onboarding.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.otherElements["documentPicker.sheet"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAddServerImportKeyPresentsDocumentPicker() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        openAddServerSheet(in: app)

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = app.buttons["editServer.importKey"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.otherElements["documentPicker.sheet"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOnboardingCreatesServerAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live onboarding test.")

        let app = configuredApp()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: live.name,
            host: live.host,
            port: live.port,
            username: live.username
        )

        app.buttons["onboarding.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.staticTexts[live.keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        let trustButton = app.buttons["knownHostsPrompt.trust"]
        if trustButton.waitForExistence(timeout: 10) {
            trustButton.tap()
        }

        let terminalNavigationBar = app.navigationBars[live.name]
        let didReachTerminal = terminalNavigationBar.waitForExistence(timeout: 25)
            || app.buttons["Disconnect"].waitForExistence(timeout: 5)
            || app.scrollViews["Extra terminal keys"].waitForExistence(timeout: 5)

        XCTAssertTrue(didReachTerminal)

        let moreButton = app.buttons["terminal.more"]
        XCTAssertTrue(moreButton.waitForExistence(timeout: 5))
        moreButton.tap()
        XCTAssertTrue(app.buttons["Connection Report"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOnboardingCreatesPersistentTmuxSessionAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live persistent tmux onboarding test.")
        let name = live.name + " tmux"

        let app = configuredApp()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: name,
            host: live.host,
            port: live.port,
            username: live.username
        )

        app.buttons["onboarding.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.staticTexts[live.keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
        if let value = tmuxSwitch.value as? String, value == "0" {
            tmuxSwitch.tap()
        }

        app.buttons["onboarding.continue"].tap()

        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        let trustButton = app.buttons["knownHostsPrompt.trust"]
        if trustButton.waitForExistence(timeout: 10) {
            trustButton.tap()
        }

        let terminalNavigationBar = app.navigationBars[name]
        let didReachTerminal = terminalNavigationBar.waitForExistence(timeout: 25)
            || app.buttons["terminal.more"].waitForExistence(timeout: 5)
            || app.buttons["Disconnect"].waitForExistence(timeout: 5)

        XCTAssertTrue(didReachTerminal)
        XCTAssertFalse(app.staticTexts["Preparing persistent tmux session…"].exists)
    }

    @MainActor
    func testPersistentTmuxSessionRestoresAfterRelaunchWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live tmux relaunch test.")
        let sessionName = live.name + " relaunch"
        let app = configuredApp()

        app.launch()
        completePersistentTmuxOnboarding(
            in: app,
            serverName: sessionName,
            live: live
        )

        let terminalNavigationBar = app.navigationBars[sessionName]
        let initialTerminalReady = terminalNavigationBar.waitForExistence(timeout: 25)
            || app.buttons["terminal.more"].waitForExistence(timeout: 5)
        XCTAssertTrue(initialTerminalReady)

        app.terminate()
        app.launchArguments.removeAll { $0 == "-TERMEX_UI_TEST_RESET" }
        app.launch()

        XCTAssertFalse(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 3))
        let restoredTerminalReady = terminalNavigationBar.waitForExistence(timeout: 25)
            || app.buttons["terminal.more"].waitForExistence(timeout: 10)
            || app.buttons["Disconnect"].waitForExistence(timeout: 10)
        XCTAssertTrue(restoredTerminalReady)
    }

    @MainActor
    func testOnboardingDemoModeSeedsFakeDataAndAvoidsLiveSSH() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let demoButton = app.buttons["Enable Demo Mode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()

        XCTAssertTrue(app.buttons["Demo Mode Enabled"].waitForExistence(timeout: 2))

        let addLaterButton = app.buttons["onboarding.addLater"]
        XCTAssertTrue(addLaterButton.exists)
        addLaterButton.tap()

        XCTAssertTrue(app.staticTexts["Demo Mode Enabled"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Demo Server"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Demo Workspace"].waitForExistence(timeout: 5))

        let demoServerRow = app.cells.containing(.staticText, identifier: "Demo Server").firstMatch
        XCTAssertTrue(demoServerRow.waitForExistence(timeout: 5))
        demoServerRow.tap()

        XCTAssertTrue(app.navigationBars["Demo Server"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["terminal.more"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["knownHostsPrompt.trust"].waitForExistence(timeout: 2))
    }

    @MainActor
    func testPersistentTmuxToggleExplainsServerRequirement() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: "Tmux Requirement",
            host: "example.invalid",
            port: "22",
            username: "termex"
        )

        app.buttons["onboarding.continue"].tap()

        let autoSegment = app.segmentedControls.buttons["Auto"]
        XCTAssertTrue(autoSegment.waitForExistence(timeout: 5))
        autoSegment.tap()

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
        if let value = tmuxSwitch.value as? String, value == "0" {
            tmuxSwitch.tap()
        }

        XCTAssertTrue(app.staticTexts["Requires tmux to be installed on the server."].waitForExistence(timeout: 5))
    }

    private func configuredApp(directImport: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = [
            "-TERMEX_UI_TESTING",
            "-TERMEX_UI_TEST_RESET",
            "-TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT",
            "-ApplePersistenceIgnoreState",
            "YES"
        ]
        if directImport {
            arguments.append("-TERMEX_UI_TEST_DIRECT_IMPORT")
        }
        app.launchArguments += arguments
        app.launchEnvironment["TERMEX_UI_TEST_KEY_NAME"] = runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_KEY_NAME") ?? fixtureKeyName
        app.launchEnvironment["TERMEX_UI_TEST_KEY_TEXT"] = runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_KEY_TEXT") ?? fixtureKeyText
        return app
    }

    private func configuredKeyName() -> String {
        runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_KEY_NAME") ?? fixtureKeyName
    }

    private func requireLiveSSHConfiguration(_ message: String) throws -> LiveSSHTestConfiguration {
        guard let configuration = LiveSSHTestConfiguration.load(read: runtimeConfigurationValue(forKey:)) else {
            throw XCTSkip(message)
        }
        return configuration
    }

    private func openAddServerSheet(in app: XCUIApplication) {
        let addLaterButton = app.buttons["onboarding.addLater"]
        XCTAssertTrue(addLaterButton.waitForExistence(timeout: 10))
        addLaterButton.tap()

        let rootNavBar = app.navigationBars["Termex"]
        XCTAssertTrue(rootNavBar.waitForExistence(timeout: 10))

        let toolbarButton = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(toolbarButton.waitForExistence(timeout: 5))
        toolbarButton.tap()

        let addServerMenuItem = app.buttons["Add Server"]
        XCTAssertTrue(addServerMenuItem.waitForExistence(timeout: 5))
        addServerMenuItem.tap()

        XCTAssertTrue(app.navigationBars["Add Server"].waitForExistence(timeout: 5))
    }

    private func runtimeConfigurationValue(forKey key: String) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let value = environment[key], !value.isEmpty {
            return value
        }

        guard
            let data = FileManager.default.contents(atPath: runtimeConfigPath),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dictionary = plist as? [String: String]
        else {
            return nil
        }

        return dictionary[key]
    }

    private func fillConnectionDetails(
        in app: XCUIApplication,
        name: String,
        host: String,
        port: String,
        username: String
    ) {
        let nameField = app.textFields["onboarding.connection.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.clearAndTypeText(name)

        let hostField = app.textFields["onboarding.connection.host"]
        XCTAssertTrue(hostField.exists)
        hostField.clearAndTypeText(host)

        let portField = app.textFields["onboarding.connection.port"]
        XCTAssertTrue(portField.exists)
        portField.clearAndTypeText(port)

        let usernameField = app.textFields["onboarding.connection.username"]
        XCTAssertTrue(usernameField.exists)
        usernameField.clearAndTypeText(username)
    }

    private func completePersistentTmuxOnboarding(
        in app: XCUIApplication,
        serverName: String,
        live: LiveSSHTestConfiguration
    ) {
        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: serverName,
            host: live.host,
            port: live.port,
            username: live.username
        )

        app.buttons["onboarding.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.staticTexts[live.keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
        if let value = tmuxSwitch.value as? String, value == "0" {
            tmuxSwitch.tap()
        }

        app.buttons["onboarding.continue"].tap()

        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        let trustButton = app.buttons["knownHostsPrompt.trust"]
        if trustButton.waitForExistence(timeout: 10) {
            trustButton.tap()
        }
    }
}

private extension XCUIElement {
    func clearAndTypeText(_ text: String) {
        focusForTyping()

        if let stringValue = value as? String, !stringValue.isEmpty {
            let deleteSequence = String(repeating: XCUIKeyboardKey.delete.rawValue, count: stringValue.count)
            typeText(deleteSequence)
        }

        typeText(text)
    }

    private func focusForTyping() {
        if waitForKeyboardFocus(timeout: 0.5) {
            return
        }

        for _ in 0..<3 {
            tap()
            if waitForKeyboardFocus(timeout: 0.5) {
                return
            }

            coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if waitForKeyboardFocus(timeout: 0.5) {
                return
            }
        }
    }

    private func waitForKeyboardFocus(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "hasKeyboardFocus == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
