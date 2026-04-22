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

        app.buttons["onboarding.connection.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.staticTexts[keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        XCTAssertTrue(app.staticTexts["Review"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding.createServer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["onboarding.tmux.enabled"].waitForExistence(timeout: 5))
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

        app.buttons["onboarding.connection.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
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
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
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

        app.buttons["onboarding.connection.continue"].tap()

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

        XCTAssertTrue(app.switches["onboarding.tmux.enabled"].waitForExistence(timeout: 5))
        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        let trustButton = app.buttons["knownHostsPrompt.trust"]
        if trustButton.waitForExistence(timeout: 10) {
            trustButton.tap()
        }

        XCTAssertTrue(waitForTerminalReady(named: live.name, in: app, timeout: 25))
    }

    @MainActor
    func testOnboardingAllowsSlowHostTrustAndDisconnectsFromTerminalWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live trust timing test.")
        let serverName = live.name + " trust wait"

        let app = configuredApp()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: serverName,
            host: live.host,
            port: live.port,
            username: live.username
        )

        app.buttons["onboarding.connection.continue"].tap()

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

        let trustButtons = app.buttons.matching(identifier: "knownHostsPrompt.trust")
        let trustButton = trustButtons.firstMatch
        XCTAssertTrue(trustButton.waitForExistence(timeout: 10))
        XCTAssertEqual(trustButtons.count, 1)
        sleep(12)
        trustButton.tap()

        XCTAssertTrue(waitForTerminalReady(named: serverName, in: app, timeout: 40))

        let disconnectButton = app.buttons["terminal.disconnect"]
        XCTAssertTrue(tapWhenHittable(disconnectButton, in: app, timeout: 8))

        let terminalSurface = app.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch
        XCTAssertTrue(waitForVisibility(of: terminalSurface, visible: false, timeout: 10))
        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testOnboardingBadPasswordDoesNotCrashAgainstLiveSSH() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live bad-password onboarding test.")

        let app = configuredApp()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: live.name + " bad password",
            host: live.host,
            port: live.port,
            username: live.username
        )

        app.buttons["onboarding.connection.continue"].tap()

        let passwordField = app.secureTextFields["Enter password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.clearAndTypeText("definitely-wrong-password")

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

        let terminalSurface = app.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch
        let didReachTerminal = terminalSurface.waitForExistence(timeout: 25)
            || app.buttons["terminal.disconnect"].waitForExistence(timeout: 5)
            || app.buttons["terminal.more"].waitForExistence(timeout: 5)
        XCTAssertTrue(didReachTerminal)

        let authError = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "rejected your credentials")
        ).firstMatch
        let errorSheet = app.navigationBars["Connection Error"].firstMatch
        let retryWithPassword = app.buttons["Connect with Password"]

        XCTAssertTrue(
            authError.waitForExistence(timeout: 20)
                || errorSheet.waitForExistence(timeout: 5)
                || retryWithPassword.waitForExistence(timeout: 5)
        )
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(didReachTerminal)
    }

    @MainActor
    func testOnboardingConnectsWithPasswordAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set live SSH config to run the password onboarding test.")
        guard let password = live.password else {
            throw XCTSkip("Set TERMEX_UI_TEST_PASSWORD_HOST, TERMEX_UI_TEST_PASSWORD_USERNAME, and TERMEX_UI_TEST_PASSWORD.")
        }

        let app = configuredApp()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: password.name,
            host: password.host,
            port: password.port,
            username: password.username
        )

        app.buttons["onboarding.connection.continue"].tap()

        let passwordField = app.secureTextFields["Enter password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.clearAndTypeText(password.password)

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        trustAllHostPrompts(in: app)
        XCTAssertTrue(waitForTerminalReady(named: password.name, in: app, timeout: 35))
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

        app.buttons["onboarding.connection.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.staticTexts[live.keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
        if let value = tmuxSwitch.value as? String, value == "0" {
            tmuxSwitch.tap()
        }

        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        let trustButton = app.buttons["knownHostsPrompt.trust"]
        if trustButton.waitForExistence(timeout: 10) {
            trustButton.tap()
        }

        XCTAssertTrue(waitForTerminalReady(named: name, in: app, timeout: 25))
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

        XCTAssertTrue(waitForTerminalReady(named: sessionName, in: app, timeout: 25))

        app.terminate()
        app.launchArguments.removeAll { $0 == "-TERMEX_UI_TEST_RESET" }
        app.launch()

        XCTAssertFalse(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForTerminalReady(named: sessionName, in: app, timeout: 25))
    }

    @MainActor
    func testOnboardingConnectsWithOpenSSHCertificateWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set live SSH config to run the certificate onboarding test.")
        guard let cert = live.certificate else {
            throw XCTSkip("Set TERMEX_UI_TEST_CERT_HOST, TERMEX_UI_TEST_CERT_USERNAME, and TERMEX_UI_TEST_CERT_TEXT.")
        }
        guard let certKeyText = cert.keyText else {
            throw XCTSkip("Set TERMEX_UI_TEST_CERT_KEY_TEXT to run the certificate onboarding test.")
        }

        let app = configuredApp(keyName: cert.keyName, keyText: certKeyText)
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: cert.name,
            host: cert.host,
            port: cert.port,
            username: cert.username
        )

        app.buttons["onboarding.connection.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importKeyButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importKeyButton.waitForExistence(timeout: 5))
        importKeyButton.tap()
        XCTAssertTrue(app.staticTexts[cert.keyName].waitForExistence(timeout: 5))

        let importCertButton = app.buttons["onboarding.importCertificate.destination"]
        XCTAssertTrue(importCertButton.waitForExistence(timeout: 5))
        importCertButton.tap()
        XCTAssertTrue(app.staticTexts[cert.certName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        XCTAssertTrue(app.buttons["onboarding.createServer"].waitForExistence(timeout: 5))
        app.buttons["onboarding.createServer"].tap()
        trustAllHostPrompts(in: app)

        XCTAssertTrue(waitForTerminalReady(named: cert.name, in: app, timeout: 35))
    }

    @MainActor
    func testOnboardingConnectsThroughJumpHostWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set live SSH config to run the jump-host onboarding test.")
        guard let jump = live.jump else {
            throw XCTSkip("Set TERMEX_UI_TEST_JUMP_HOST to run the jump-host onboarding test.")
        }
        let serverName = live.name + " via jump"

        let app = configuredApp()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 10))
        app.buttons["onboarding.startSetup"].tap()

        fillConnectionDetails(
            in: app,
            name: serverName,
            host: jump.targetHost,
            port: jump.targetPort,
            username: live.username
        )

        app.buttons["onboarding.connection.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()
        XCTAssertTrue(app.staticTexts[live.keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()

        let createJumpButton = app.buttons["onboarding.jump.mode.custom"]
        XCTAssertTrue(createJumpButton.waitForExistence(timeout: 5))
        createJumpButton.tap()

        let jumpNameField = app.textFields["onboarding.jump.name"]
        XCTAssertTrue(scrollToElement(jumpNameField, in: app))
        jumpNameField.clearAndTypeText(jump.name)
        app.typeText("\n")

        let jumpHostField = app.textFields["onboarding.jump.host"]
        XCTAssertTrue(scrollToElement(jumpHostField, in: app))
        jumpHostField.clearAndTypeText(jump.host)
        app.typeText("\n")

        let jumpPortField = app.textFields["onboarding.jump.port"]
        XCTAssertTrue(scrollToElement(jumpPortField, in: app))
        jumpPortField.clearAndTypeText(jump.port)

        let jumpUsernameField = app.textFields["onboarding.jump.username"]
        XCTAssertTrue(scrollToElement(jumpUsernameField, in: app))
        jumpUsernameField.clearAndTypeText(jump.username)

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        XCTAssertTrue(app.buttons["onboarding.createServer"].waitForExistence(timeout: 5))
        app.buttons["onboarding.createServer"].tap()
        trustAllHostPrompts(in: app)

        XCTAssertTrue(waitForTerminalReady(named: serverName, in: app, timeout: 45))
    }

    @MainActor
    func testManualLocalPortForwardStartsAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set live SSH config to run the port-forward UI test.")
        let serverName = live.name + " forward"
        let bindPort = String(Int.random(in: 24_000...29_000))

        let app = configuredApp()
        app.launch()
        completeKeyOnboarding(in: app, serverName: serverName, live: live, persistentTmux: false)
        XCTAssertTrue(waitForTerminalReady(named: serverName, in: app, timeout: 35))

        let portForwardsButton = app.buttons["terminal.portForwards"]
        XCTAssertTrue(portForwardsButton.waitForExistence(timeout: 5))
        XCTAssertTrue(tapWhenHittable(portForwardsButton, in: app, timeout: 5))
        let forwardsSheet = app.descendants(matching: .any).matching(identifier: "terminal.forwardsSheet").firstMatch
        XCTAssertTrue(forwardsSheet.waitForExistence(timeout: 5) || app.navigationBars["Forwards"].waitForExistence(timeout: 2))

        let bindPortField = app.textFields["forwards.bindPort"]
        XCTAssertTrue(bindPortField.waitForExistence(timeout: 5))
        bindPortField.clearAndTypeText(bindPort)

        let targetHostField = app.textFields["forwards.targetHost"]
        XCTAssertTrue(targetHostField.waitForExistence(timeout: 5))
        targetHostField.clearAndTypeText("127.0.0.1")
        app.typeText("\n")

        let targetPortField = app.textFields["forwards.targetPort"]
        XCTAssertTrue(targetPortField.waitForExistence(timeout: 5))
        targetPortField.clearAndTypeText(live.port)

        app.buttons["forwards.start"].tap()

        XCTAssertTrue(
            app.staticTexts["L 127.0.0.1:\(bindPort) -> 127.0.0.1:\(live.port)"]
                .waitForExistence(timeout: 10)
        )
    }

    @MainActor
    func testSettingsThemePickerShowsCuratedThemes() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let addLaterButton = app.buttons["onboarding.addLater"]
        XCTAssertTrue(addLaterButton.waitForExistence(timeout: 10))
        addLaterButton.tap()

        let settingsButton = app.buttons["root.settings"]
        XCTAssertTrue(scrollToElement(settingsButton, in: app))
        settingsButton.tap()

        let colorSchemeButton = app.buttons["settings.colorScheme"]
        XCTAssertTrue(scrollToElement(colorSchemeButton, in: app))
        colorSchemeButton.tap()

        for theme in ["whiteOnBlack", "phosphorGreen", "amberCRT", "ocean", "nordNight", "solarizedDark", "blackOnWhite", "paper", "sepia", "forestMist"] {
            let themeButton = app.buttons["settings.theme.\(theme)"]
            XCTAssertTrue(scrollToElement(themeButton, in: app), "Missing theme \(theme)")
        }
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

        let demoServerRow = app.buttons["root.server.Demo Server"]
        XCTAssertTrue(demoServerRow.waitForExistence(timeout: 5))
        demoServerRow.tap()

        XCTAssertTrue(app.buttons["terminal.more"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["knownHostsPrompt.trust"].waitForExistence(timeout: 2))
    }

    @MainActor
    func testDemoTerminalTapTogglesKeyboardFocus() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        openDemoTerminal(in: app)

        XCTAssertFalse(app.keyboards.element.exists)
        let terminalSurface = demoTerminalTapCoordinate(in: app)

        terminalSurface.tap()
        XCTAssertTrue(waitForKeyboard(true, in: app))

        terminalSurface.tap()
        XCTAssertTrue(waitForKeyboard(false, in: app))
    }

    @MainActor
    func testDemoTerminalCtrlModifierAppliesToTypedInput() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        openDemoTerminal(in: app)

        demoTerminalTapCoordinate(in: app).tap()
        XCTAssertTrue(waitForKeyboard(true, in: app))

        let controlButton = app.buttons["Control"]
        XCTAssertTrue(controlButton.waitForExistence(timeout: 5))

        controlButton.tap()
        XCTAssertTrue(waitForValue("armed", on: controlButton))

        app.typeText("c")
        XCTAssertTrue(waitForValue("inactive", on: controlButton))
    }

    @MainActor
    func testSnippetsAddEditDuplicateFlow() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        skipOnboarding(in: app)

        let snippetsButton = app.buttons["Snippets"]
        XCTAssertTrue(scrollToElement(snippetsButton, in: app))
        snippetsButton.tap()

        let addButton = app.buttons["snippets.add"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))
        addButton.tap()

        let nameField = app.textFields["snippetEditor.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.clearAndTypeText("List root")

        let commandField = app.textFields["snippetEditor.command"]
        XCTAssertTrue(commandField.waitForExistence(timeout: 5))
        commandField.clearAndTypeText("ls -la")

        app.buttons["snippetEditor.save"].tap()

        let originalCell = app.cells.containing(.staticText, identifier: "List root").firstMatch
        XCTAssertTrue(originalCell.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["ls -la"].waitForExistence(timeout: 5))

        originalCell.swipeRight()
        let duplicateButton = app.buttons["Duplicate"]
        XCTAssertTrue(duplicateButton.waitForExistence(timeout: 5))
        duplicateButton.tap()
        XCTAssertTrue(app.staticTexts["List root Copy"].waitForExistence(timeout: 5))

        originalCell.swipeLeft()
        let editButton = app.buttons["Edit"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 5))
        editButton.tap()

        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.clearAndTypeText("List home")
        commandField.clearAndTypeText("pwd")
        app.buttons["snippetEditor.save"].tap()

        XCTAssertTrue(app.staticTexts["List home"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["pwd"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testExtraKeyFunctionRowScrollAndModifierStates() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        skipOnboarding(in: app)
        openSettings(in: app)

        let extraKeysButton = app.buttons["settings.extraKeys"]
        XCTAssertTrue(scrollToElement(extraKeysButton, in: app))
        extraKeysButton.tap()

        let functionRowPreset = app.descendants(matching: .any)
            .matching(identifier: "settings.extraKeys.preset.functionRow")
            .firstMatch
        XCTAssertTrue(scrollToElement(functionRowPreset, in: app), app.debugDescription)
        functionRowPreset.tap()

        app.navigationBars["Extra Keys"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Settings"].buttons.element(boundBy: 0).tap()

        let demoTerminalButton = app.buttons["root.openDemoTerminal"]
        XCTAssertTrue(scrollToElement(demoTerminalButton, in: app))
        demoTerminalButton.tap()

        let extraKeyScroll = app.descendants(matching: .any)
            .matching(identifier: "terminal.extraKeys")
            .firstMatch
        XCTAssertTrue(extraKeyScroll.waitForExistence(timeout: 5))

        let controlButton = app.descendants(matching: .any)
            .matching(identifier: "terminal.extraKey.ctrl")
            .firstMatch
        XCTAssertTrue(controlButton.waitForExistence(timeout: 5))
        controlButton.doubleTap()
        XCTAssertTrue(waitForValue("locked", on: controlButton))
        controlButton.tap()
        XCTAssertTrue(waitForValue("inactive", on: controlButton))

        let altButton = app.descendants(matching: .any)
            .matching(identifier: "terminal.extraKey.alt")
            .firstMatch
        XCTAssertTrue(altButton.waitForExistence(timeout: 5))
        altButton.tap()
        XCTAssertTrue(waitForValue("armed", on: altButton))

        let f12Button = app.descendants(matching: .any)
            .matching(identifier: "terminal.extraKey.f12")
            .firstMatch
        XCTAssertTrue(swipeLeftUntilHittable(f12Button, in: extraKeyScroll))
    }

    @MainActor
    func testWorkspacePaneCloseDisconnectsAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set live SSH config to run the workspace pane close test.")
        let serverName = live.name + " workspace"

        let app = configuredApp()
        app.launch()

        completeKeyOnboarding(in: app, serverName: serverName, live: live, persistentTmux: false)
        XCTAssertTrue(waitForTerminalReady(named: serverName, in: app, timeout: 35))

        let disconnectButton = app.buttons["terminal.disconnect"]
        XCTAssertTrue(tapWhenHittable(disconnectButton, in: app, timeout: 8))
        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))

        let workspaceButton = app.buttons["Multi-Terminal"]
        XCTAssertTrue(scrollToElement(workspaceButton, in: app))
        workspaceButton.tap()

        let addSessionButton = app.buttons.matching(identifier: "workspace.addSession").firstMatch
        XCTAssertTrue(addSessionButton.waitForExistence(timeout: 5))
        addSessionButton.tap()

        let serverButton = app.buttons["workspace.server.\(serverName)"]
        XCTAssertTrue(serverButton.waitForExistence(timeout: 5))
        serverButton.tap()

        let closeButton = app.buttons["terminal.pane.close"]
        XCTAssertTrue(closeButton.waitForExistence(timeout: 20))
        closeButton.tap()

        XCTAssertTrue(addSessionButton.waitForExistence(timeout: 5))
        XCTAssertFalse(closeButton.exists)
    }

    @MainActor
    func testPersistentTmuxToggleAppearsOnReview() throws {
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

        app.buttons["onboarding.connection.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
    }

    @MainActor
    private func configuredApp(
        directImport: Bool = true,
        keyName: String? = nil,
        keyText: String? = nil
    ) -> XCUIApplication {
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
        app.launchEnvironment["TERMEX_UI_TEST_KEY_NAME"] = keyName ?? runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_KEY_NAME") ?? fixtureKeyName
        app.launchEnvironment["TERMEX_UI_TEST_KEY_TEXT"] = keyText ?? runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_KEY_TEXT") ?? fixtureKeyText
        if let certificateName = runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_CERT_NAME") {
            app.launchEnvironment["TERMEX_UI_TEST_CERT_NAME"] = certificateName
        }
        if let certificateText = runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_CERT_TEXT") {
            app.launchEnvironment["TERMEX_UI_TEST_CERT_TEXT"] = certificateText
        }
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

    @MainActor
    private func openDemoTerminal(in app: XCUIApplication) {
        let demoButton = app.buttons["Enable Demo Mode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()

        let addLaterButton = app.buttons["onboarding.addLater"]
        if addLaterButton.waitForExistence(timeout: 10) {
            addLaterButton.tap()
        } else if app.navigationBars["Termex"].waitForExistence(timeout: 5) {
            // Demo mode may already have advanced to the main shell surface.
        } else {
            XCTFail("Expected onboarding add-later button or main shell after enabling demo mode")
        }

        let demoTerminalButton = app.buttons["root.openDemoTerminal"].firstMatch.exists
            ? app.buttons["root.openDemoTerminal"]
            : app.buttons["Demo Terminal"]
        XCTAssertTrue(demoTerminalButton.waitForExistence(timeout: 10))
        demoTerminalButton.tap()

        XCTAssertTrue(app.navigationBars["Demo Terminal"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func skipOnboarding(in app: XCUIApplication) {
        let addLaterButton = app.buttons["onboarding.addLater"]
        XCTAssertTrue(addLaterButton.waitForExistence(timeout: 10))
        addLaterButton.tap()
        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        let settingsButton = app.buttons["root.settings"]
        XCTAssertTrue(scrollToElement(settingsButton, in: app))
        settingsButton.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    @MainActor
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

    @MainActor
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

    @MainActor
    private func completePersistentTmuxOnboarding(
        in app: XCUIApplication,
        serverName: String,
        live: LiveSSHTestConfiguration
    ) {
        completeKeyOnboarding(in: app, serverName: serverName, live: live, persistentTmux: true)
    }

    @MainActor
    private func completeKeyOnboarding(
        in app: XCUIApplication,
        serverName: String,
        live: LiveSSHTestConfiguration,
        persistentTmux: Bool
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

        app.buttons["onboarding.connection.continue"].tap()

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let importButton = app.buttons["onboarding.importKey.destination"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        XCTAssertTrue(app.staticTexts[live.keyName].waitForExistence(timeout: 5))

        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.continue"].tap()

        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
        if persistentTmux, let value = tmuxSwitch.value as? String, value == "0" {
            tmuxSwitch.tap()
        }

        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        trustAllHostPrompts(in: app)
    }

    @MainActor
    private func trustAllHostPrompts(in app: XCUIApplication, maxPrompts: Int = 3) {
        for index in 0..<maxPrompts {
            let trustButton = app.buttons["knownHostsPrompt.trust"]
            let timeout: TimeInterval = index == 0 ? 8 : 2
            if trustButton.waitForExistence(timeout: timeout) {
                trustButton.tap()
            } else {
                return
            }
        }
    }

    @MainActor
    private func waitForTerminalReady(
        named name: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> Bool {
        let disconnectButton = app.buttons["terminal.disconnect"]
        let reconnectButton = app.buttons["Reconnect"]
        let errorSheet = app.navigationBars["Connection Error"]
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            if disconnectButton.exists, disconnectButton.label == "Disconnect" {
                return true
            }
            if reconnectButton.exists || errorSheet.exists {
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }

        print("waitForTerminalReady timed out. App hierarchy:\n\(app.debugDescription)")
        return false
    }

    @MainActor
    private func waitForValue(_ value: String, on element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func demoTerminalTapCoordinate(in app: XCUIApplication) -> XCUICoordinate {
        let terminalSurface = app.textViews["demoTerminal.screen"]
        if terminalSurface.waitForExistence(timeout: 5) {
            return terminalSurface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        }
        return app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    }

    @MainActor
    private func waitForKeyboard(_ visible: Bool, in app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "exists == %@", NSNumber(value: visible))
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app.keyboards.element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func waitForVisibility(
        of element: XCUIElement,
        visible: Bool,
        timeout: TimeInterval = 5
    ) -> Bool {
        let predicate = NSPredicate(format: "exists == %@", NSNumber(value: visible))
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func scrollToElement(_ element: XCUIElement, in app: XCUIApplication, maxScrolls: Int = 12) -> Bool {
        if element.isHittable {
            return true
        }

        let scrollables = [
            app.tables.firstMatch,
            app.collectionViews.firstMatch,
            app.scrollViews.firstMatch
        ].filter { $0.exists }
        let scrollable = scrollables.first

        for _ in 0..<maxScrolls {
            if element.isHittable {
                return true
            }
            if let scrollable {
                scrollable.swipeUp()
            } else {
                app.swipeUp()
            }
        }

        return element.waitForExistence(timeout: 2) && element.isHittable
    }

    @MainActor
    private func swipeLeftUntilHittable(
        _ element: XCUIElement,
        in container: XCUIElement,
        maxSwipes: Int = 10
    ) -> Bool {
        if element.isHittable {
            return true
        }

        for _ in 0..<maxSwipes {
            container.swipeLeft()
            if element.waitForExistence(timeout: 1), element.isHittable {
                return true
            }
        }

        return element.exists && element.isHittable
    }

    @MainActor
    private func tapWhenHittable(
        _ element: XCUIElement,
        in app: XCUIApplication,
        timeout: TimeInterval = 5
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            if element.exists && element.isHittable {
                element.tap()
                return true
            }
            if element.exists, !element.frame.isEmpty, app.frame.intersects(element.frame) {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return true
            }
            _ = scrollToElement(element, in: app, maxScrolls: 1)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        return false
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
            tapIfPossible()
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

    private func tapIfPossible() {
        if isHittable {
            tap()
        } else {
            coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }
}
