import XCTest

final class TermexUITests: XCTestCase {
    private let runtimeConfigPath = "/tmp/termex-ui-test-config.plist"
    private let fixtureKeyName = "test_id_ed25519"
    private let seededTransfersArgument = "-TERMEX_UI_TEST_SEED_TRANSFERS"
    /// Made for these tests. The key is public, so never let a server accept it.
    static let fixtureKeyText = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
    QyNTUxOQAAACCsahUJmYTcpJAnst/Rq3Rs5XOS3OVWV/quh2NwrHM1tAAAAJjQOeo30Dnq
    NwAAAAtzc2gtZWQyNTUxOQAAACCsahUJmYTcpJAnst/Rq3Rs5XOS3OVWV/quh2NwrHM1tA
    AAAEALef5e/XhUx1lKXXawyibGPj/whwTpURYzHru4ASXzwqxqFQmZhNykkCey39GrdGzl
    c5Lc5VZX+q6HY3CsczW0AAAADnRlcm1leC11aS10ZXN0AQIDBAUGBw==
    -----END OPENSSH PRIVATE KEY-----
    """

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testOnboardingImportsKeyInlineAndReachesFinish() throws {
        let app = configuredApp()
        let keyName = configuredKeyName()
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: "UITest Server",
            host: "example.invalid",
            port: "2222",
            username: "termex"
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let importButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importButton, in: app))
        importButton.tap()

        assertImportedItemSelected(named: keyName, in: app)

        app.buttons["onboarding.connection.continue"].tap()

        XCTAssertTrue(app.staticTexts["Finish"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding.createServer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["onboarding.tmux.enabled"].waitForExistence(timeout: 5))
        // The review row reads "Name, UITest Server" (label and value of one row).
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "UITest Server")).firstMatch.exists)
    }

    @MainActor
    func testOnboardingImportKeyPresentsDocumentPicker() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: "UITest Picker",
            host: "example.invalid",
            port: "2222",
            username: "termex"
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let keyToggle = generateKey(named: "Picker Key", from: "onboarding.generateKey.destination", in: app)
        for button in ["onboarding.importKey.destination", "onboarding.importCertificate.destination"] {
            openAndCancelDocumentPicker(from: button, in: app)
            openAndCancelDocumentPicker(from: button, in: app)
            assertSelected(keyToggle, in: app)
        }
        assertText("example.invalid", in: "onboarding.connection.host", app: app)
        assertText("UITest Picker", in: "onboarding.connection.name", app: app)
    }

    @MainActor
    func testOnboardingJumpHostPickersKeepTheDraft() throws {
        let app = configuredApp(directImport: false)
        app.launch()
        openJumpHostKeyRows(in: app)

        let keyToggle = generateKey(named: "Jump Picker Key", from: "onboarding.generateKey.jumpHost", in: app)
        for button in ["onboarding.importKey.jumpHost", "onboarding.importCertificate.jumpHost"] {
            openAndCancelDocumentPicker(from: button, in: app)
            openAndCancelDocumentPicker(from: button, in: app)
            assertSelected(keyToggle, in: app)
        }
        assertText("bastion.example.invalid", in: "onboarding.jump.host", app: app)
    }

    @MainActor
    func testOnboardingKeyPickerKeepsTheSelectedCertificate() throws {
        let app = certificateImportApp()
        app.launch()
        startOnboardingSetup(in: app)
        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()
        assertKeyPickerKeepsCertificate(
            importedWith: "onboarding.importCertificate.destination", keyButton: "onboarding.importKey.destination", in: app
        )
    }

    @MainActor
    func testOnboardingJumpHostKeyPickerKeepsTheSelectedCertificate() throws {
        let app = certificateImportApp()
        app.launch()
        openJumpHostKeyRows(in: app)
        assertKeyPickerKeepsCertificate(
            importedWith: "onboarding.importCertificate.jumpHost", keyButton: "onboarding.importKey.jumpHost", in: app
        )
    }

    @MainActor
    func testAddServerKeyPickerKeepsTheSelectedCertificate() throws {
        let app = certificateImportApp()
        app.launch()
        openAddServerSheet(in: app)
        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()
        assertKeyPickerKeepsCertificate(
            importedWith: "editServer.importCertificate", keyButton: "editServer.importKey", in: app
        )
    }

    @MainActor
    func testFailedOptionalConnectionTestLeavesCreateEnabled() throws {
        let app = configuredApp()
        app.launchArguments += ["-TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE"]
        app.launchEnvironment["TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE"] = "1"
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: "Probe Failure",
            host: "127.0.0.1",
            port: "1",
            username: "termex"
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importButton, in: app))
        importButton.tap()
        assertImportedItemSelected(named: configuredKeyName(), in: app)

        app.buttons["onboarding.connection.continue"].tap()

        let createButton = app.buttons["onboarding.createServer"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        XCTAssertTrue(createButton.isEnabled)

        let testButton = app.buttons["Test Connection"].firstMatch
        XCTAssertTrue(scrollToElement(testButton, in: app))
        scrollAboveOnboardingFooter(testButton, footer: createButton, in: app)
        XCTAssertTrue(tapWhenHittable(testButton, in: app))

        let failure = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "Connection test failed")
        ).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 45))
        XCTAssertTrue(createButton.exists)
        XCTAssertTrue(createButton.isEnabled)
    }

    @MainActor
    func testAddServerImportKeyPresentsDocumentPicker() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        openAddServerSheet(in: app)

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let hostField = app.textFields["editServer.host"]
        XCTAssertTrue(scrollToElement(hostField, in: app))
        hostField.clearAndTypeText("picker.example.invalid")
        dismissEditServerKeyboard(in: app)

        let keyToggle = generateKey(named: "Picker Key", from: "editServer.generateKey", in: app)
        for button in ["editServer.importKey", "editServer.importCertificate"] {
            openAndCancelDocumentPicker(from: button, in: app)
            openAndCancelDocumentPicker(from: button, in: app)
            XCTAssertTrue(app.navigationBars["Add Server"].exists)
            assertSelected(keyToggle, in: app)
        }
        assertText("picker.example.invalid", in: "editServer.host", app: app)
    }

    @MainActor
    func testGenerateKeySelectsOnlyTheKeyOfItsOwnSheet() throws {
        let app = configuredApp(directImport: false)
        app.launch()
        openAddServerSheet(in: app)
        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let sheet = app.navigationBars["Generate Key"]
        func openSheet() {
            XCTAssertTrue(tapWhenHittable(app.buttons["editServer.generateKey"].firstMatch, in: app, timeout: 10))
            XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        }
        func generate(_ name: String) {
            openSheet()
            let nameField = app.textFields["Name (optional)"]
            XCTAssertTrue(nameField.waitForExistence(timeout: 5))
            XCTAssertTrue(nameField.isEnabled)
            nameField.tap()
            nameField.typeText(name)
            sheet.buttons["Generate"].tap()
            XCTAssertTrue(sheet.buttons["Done"].waitForExistence(timeout: 5))
            XCTAssertFalse(nameField.isEnabled)
            XCTAssertTrue(app.buttons["Copy Public Key"].isEnabled)
            sheet.buttons["Done"].tap()
            XCTAssertTrue(waitForVisibility(of: sheet, visible: false))
        }
        func row(_ name: String) -> XCUIElement {
            app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        }
        func assertRow(_ name: String, isOn: Bool) {
            XCTAssertTrue(scrollToElement(row(name), in: app), "\(name) is missing")
            XCTAssertEqual(row(name).value as? String, isOn ? "1" : "0", name)
        }

        generate("First Key")
        assertRow("First Key", isOn: true)
        // The element fills the row, and a tap on the label does not turn the switch inside it.
        let control = row("First Key").switches.firstMatch
        (control.exists ? control : row("First Key")).tap()
        assertRow("First Key", isOn: false)

        openSheet()
        sheet.buttons["Cancel"].tap()
        XCTAssertTrue(waitForVisibility(of: sheet, visible: false))
        assertRow("First Key", isOn: false)

        generate("Second Key")
        assertRow("Second Key", isOn: true)
        assertRow("First Key", isOn: false)
    }

    @MainActor
    func testAddServerPasswordSaveAndEditFlow() throws {
        let app = configuredApp(directImport: false)
        addUIInterruptionMonitor(withDescription: "Password AutoFill save prompt") { interruption in
            let decline = interruption.buttons.matching(
                NSPredicate(format: "label IN %@", ["Not Now", "Don't Save"])
            ).firstMatch
            guard decline.exists else { return false }
            decline.tap()
            return true
        }
        app.launch()

        openAddServerSheet(in: app)

        app.textFields["editServer.name"].clearAndTypeText("Saved Local Server")
        tapEditServerKeyboardNext(in: app)
        app.typeText("example.invalid")
        tapEditServerKeyboardNext(in: app)
        tapEditServerKeyboardNext(in: app)
        app.typeText("termex")
        tapEditServerKeyboardNext(in: app)
        app.typeText("secret")
        dismissEditServerKeyboard(in: app)
        app.buttons["editServer.save"].tap()
        // iOS 27 offers "Save Password?" in a sheet several seconds after the
        // server is saved; it blocks touches and typing until it is declined.
        dismissSystemPasswordSavePromptIfNeeded(in: app, timeout: 15)

        let savedRow = app.descendants(matching: .any).matching(identifier: "root.server.Saved Local Server").firstMatch
        XCTAssertTrue(savedRow.waitForExistence(timeout: 5))

        let editButton = app.buttons["root.server.Saved Local Server.edit"].firstMatch
        XCTAssertTrue(editButton.waitForExistence(timeout: 5))
        dismissSystemPasswordSavePromptIfNeeded(in: app, timeout: 0.5)
        XCTAssertTrue(scrollToElement(editButton, in: app))
        editButton.tap()

        let nameField = app.textFields["editServer.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        for _ in 0..<3 where nameField.value as? String != "Edited Local Server" {
            dismissSystemPasswordSavePromptIfNeeded(in: app, timeout: 0.5)
            nameField.clearAndTypeText("Edited Local Server")
        }
        XCTAssertEqual(nameField.value as? String, "Edited Local Server")
        dismissEditServerKeyboard(in: app)
        let startupField = app.textFields["editServer.startupCommand"]
        // Scroll the edit sheet's form, not the server list behind it.
        let editForm = app.collectionViews.containing(.textField, identifier: "editServer.name").firstMatch
        XCTAssertTrue(editForm.waitForExistence(timeout: 5))
        for _ in 0..<12 where !startupField.isHittable {
            dismissSystemPasswordSavePromptIfNeeded(in: app, timeout: 0.2)
            editForm.swipeUp()
        }
        XCTAssertTrue(startupField.isHittable)
        startupField.clearAndTypeText("pwd")
        dismissEditServerKeyboard(in: app)
        app.buttons["editServer.save"].tap()

        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "root.server.Edited Local Server").firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "root.server.Saved Local Server").firstMatch.exists)
    }

    @MainActor
    func testReopenedServerShowsTheSavedSignInChoice() throws {
        let app = configuredApp(directImport: false)
        app.launchArguments += ["-TERMEX_UI_TEST_DEMO_ROOT"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))

        let bar = app.navigationBars["Edit Server"]
        let form = app.collectionViews.containing(.textField, identifier: "editServer.name").firstMatch
        func choice(_ name: String) -> XCUIElement { app.segmentedControls.buttons[name].firstMatch }
        func open(showing name: String, after ending: String) {
            let server = app.buttons["root.server.Demo Server"].firstMatch
            XCTAssertTrue(scrollToElement(server, in: app), "Could not find the demo server")
            server.press(forDuration: 0.6)
            let edit = app.buttons["Edit Server"].firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            edit.tap()
            XCTAssertTrue(form.waitForExistence(timeout: 5))
            for _ in 0..<12 where !choice(name).isHittable { form.swipeUp() }
            for other in ["Password", "Key", "Auto"] {
                XCTAssertEqual(choice(other).isSelected, other == name, "\(other) after \(ending)")
            }
        }
        func discard() {
            bar.buttons["Cancel"].tap()
            let discardChanges = app.buttons["Discard Changes"].firstMatch
            XCTAssertTrue(discardChanges.waitForExistence(timeout: 5))
            discardChanges.tap()
            XCTAssertTrue(waitForVisibility(of: bar, visible: false))
        }

        open(showing: "Password", after: "seeding")
        choice("Auto").tap()
        XCTAssertTrue(choice("Auto").isSelected)
        discard()

        open(showing: "Password", after: "a cancelled edit")
        choice("Key").tap()
        // No key is chosen, so this is refused and the form stays open.
        app.buttons["editServer.save"].tap()
        XCTAssertTrue(app.staticTexts["editServer.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(choice("Key").isSelected)
        discard()

        open(showing: "Password", after: "a refused edit")
        choice("Key").tap()
        let generate = app.buttons["editServer.generateKey"].firstMatch
        for _ in 0..<12 where !generate.isHittable { form.swipeUp() }
        _ = generateKey(named: "Sign-in Key", from: "editServer.generateKey", in: app)
        app.buttons["editServer.save"].tap()
        XCTAssertTrue(waitForVisibility(of: bar, visible: false))

        open(showing: "Key", after: "a saved edit")
    }

    @MainActor
    func testOnboardingCreatesServerAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live onboarding test.")

        let app = configuredApp()
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: live.name,
            host: live.host,
            port: live.port,
            username: live.username
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importButton, in: app))
        importButton.tap()

        assertImportedItemSelected(named: live.keyName, in: app)

        app.buttons["onboarding.connection.continue"].tap()

        XCTAssertTrue(app.switches["onboarding.tmux.enabled"].waitForExistence(timeout: 5))
        XCTAssertTrue(tapCreateServer(in: app))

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

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: serverName,
            host: live.host,
            port: live.port,
            username: live.username
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importButton, in: app))
        importButton.tap()

        assertImportedItemSelected(named: live.keyName, in: app)

        app.buttons["onboarding.connection.continue"].tap()

        XCTAssertTrue(tapCreateServer(in: app))

        let trustButtons = app.buttons.matching(identifier: "knownHostsPrompt.trust")
        let trustButton = trustButtons.firstMatch
        XCTAssertTrue(trustButton.waitForExistence(timeout: 10))
        XCTAssertEqual(trustButtons.count, 1)
        sleep(12)
        XCTAssertTrue(tapKnownHostsTrustButton(in: app, timeout: 5))

        XCTAssertTrue(waitForTerminalReady(named: serverName, in: app, timeout: 40))

        let disconnectButton = app.buttons["terminal.disconnect"]
        XCTAssertTrue(tapWhenHittable(disconnectButton, in: app, timeout: 8))
        confirmDisconnectIfAsked(in: app)

        XCTAssertTrue(waitForTerminalClosed(in: app, timeout: 15))
    }

    @MainActor
    func testOnboardingBadPasswordDoesNotCrashAgainstLiveSSH() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live bad-password onboarding test.")

        let app = configuredApp()
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: live.name + " bad password",
            host: live.host,
            port: live.port,
            username: live.username
        )

        let passwordField = app.secureTextFields["Enter password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.clearAndTypeText("definitely-wrong-password")
        dismissOnboardingKeyboard(in: app)
        dismissSystemPasswordSavePromptIfNeeded(in: app)

        app.buttons["onboarding.connection.continue"].tap()

        XCTAssertTrue(tapCreateServer(in: app))

        _ = tapKnownHostsTrustButton(in: app, timeout: 10)

        let terminalSurface = app.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch
        let didReachTerminal = terminalSurface.waitForExistence(timeout: 25)
            || app.buttons["terminal.disconnect"].waitForExistence(timeout: 5)
            || app.buttons["terminal.more"].waitForExistence(timeout: 5)
        XCTAssertTrue(didReachTerminal)

        // The error sheet also opens for other failures, so the reason itself is needed.
        let authError = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "rejected your credentials")
        ).firstMatch
        XCTAssertTrue(authError.waitForExistence(timeout: 25), "The refused password was not reported")
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testOnboardingConnectsWithPasswordAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set live SSH config to run the password onboarding test.")
        guard let password = live.password else {
            throw XCTSkip("Set TERMEX_UI_TEST_PASSWORD_HOST, TERMEX_UI_TEST_PASSWORD_USERNAME, and TERMEX_UI_TEST_PASSWORD.")
        }

        let app = configuredApp()
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: password.name,
            host: password.host,
            port: password.port,
            username: password.username
        )

        let passwordField = app.secureTextFields["Enter password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.clearAndTypeText(password.password)
        dismissOnboardingKeyboard(in: app)
        dismissSystemPasswordSavePromptIfNeeded(in: app)

        app.buttons["onboarding.connection.continue"].tap()

        XCTAssertTrue(tapCreateServer(in: app))

        trustAllHostPrompts(in: app)
        XCTAssertTrue(waitForTerminalReady(named: password.name, in: app, timeout: 35))
    }

    @MainActor
    func testOnboardingCreatesPersistentTmuxSessionAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration("Set TERMEX_UI_TEST_LIVE_HOST and TERMEX_UI_TEST_LIVE_USERNAME to run the live persistent tmux onboarding test.")
        let name = live.name + " tmux"

        let app = configuredApp()
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: name,
            host: live.host,
            port: live.port,
            username: live.username
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let importButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importButton, in: app))
        importButton.tap()

        assertImportedItemSelected(named: live.keyName, in: app)

        app.buttons["onboarding.connection.continue"].tap()

        setPersistentTmux(true, in: app)

        XCTAssertTrue(tapCreateServer(in: app))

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
        XCTAssertTrue(connectionReportShows("Started a new tmux session", in: app))

        app.terminate()
        app.launchArguments.removeAll { $0 == "-TERMEX_UI_TEST_RESET" }
        app.launch()

        XCTAssertFalse(app.buttons["onboarding.startSetup"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForTerminalReady(named: sessionName, in: app, timeout: 25))
        // A plain shell and a new tmux session look the same from outside. The report names what the
        // server answered, and it says "Reattached" only for the session that was there before.
        XCTAssertTrue(connectionReportShows("Reattached to persistent tmux session", in: app))
    }

    /// Opens Connection Report from the terminal, looks for the status, and closes the report again.
    @MainActor
    private func connectionReportShows(_ status: String, in app: XCUIApplication) -> Bool {
        guard tapWhenHittable(app.buttons["terminal.more"], in: app) else { return false }
        let report = app.buttons["Connection Report"]
        guard app.navigationBars["Terminal Actions"].waitForExistence(timeout: 5) else { return false }
        for _ in 0..<6 where !report.isHittable {
            app.swipeUp()
        }
        guard report.isHittable else { return false }
        report.tap()
        let reportBar = app.navigationBars["Connection Report"]
        guard reportBar.waitForExistence(timeout: 5) else { return false }
        let found = app.staticTexts[status].waitForExistence(timeout: 5)
        if !found { attachScreenshot(of: app, named: "connection-report") }
        reportBar.buttons["Done"].tap()
        return reportBar.waitForNonExistence(timeout: 5) && found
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

        let app = configuredApp(keyName: cert.keyName, keyText: certKeyText, certificate: cert)
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: cert.name,
            host: cert.host,
            port: cert.port,
            username: cert.username
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importKeyButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importKeyButton, in: app))
        importKeyButton.tap()
        assertImportedItemSelected(named: cert.keyName, in: app)

        let importCertButton = onboardingDestinationImportCertificateButton(in: app)
        XCTAssertTrue(scrollToElement(importCertButton, in: app))
        importCertButton.tap()
        assertImportedItemSelected(named: cert.certName, in: app)

        app.buttons["onboarding.connection.continue"].tap()

        XCTAssertTrue(tapCreateServer(in: app))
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
        app.launchEnvironment["TERMEX_UI_TEST_AUTO_JUMP"] = "1"
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: serverName,
            host: jump.targetHost,
            port: jump.targetPort,
            username: live.username
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        keySegment.tap()

        let importButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importButton, in: app))
        importButton.tap()
        assertImportedItemSelected(named: live.keyName, in: app)

        let createJumpButton = app.buttons["onboarding.jump.mode.custom"]
        XCTAssertTrue(expandOnboardingDisclosure("onboarding.section.jumpHost", revealing: createJumpButton, in: app))
        XCTAssertTrue(tapWhenHittable(createJumpButton, in: app, timeout: 5))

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

        app.buttons["onboarding.connection.continue"].tap()

        XCTAssertTrue(tapCreateServer(in: app))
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

        XCTAssertTrue(app.staticTexts["Listening: This device 127.0.0.1:\(bindPort)"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["To: 127.0.0.1:\(live.port) (server side)"].exists)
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
    func testSettingsCoreControlsAndDiagnosticsOpen() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        skipOnboarding(in: app)
        openSettings(in: app)

        let rendererButton = app.buttons["settings.renderer"]
        XCTAssertTrue(scrollToElement(rendererButton, in: app))
        XCTAssertEqual(rendererButton.value as? String, "Metal (GPU)")
        rendererButton.tap()
        XCTAssertTrue(app.navigationBars["Terminal Renderer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.renderer.metal"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.renderer.swiftTerm"].waitForExistence(timeout: 5))
        app.navigationBars["Terminal Renderer"].buttons.element(boundBy: 0).tap()

        let keepAwakeSwitch = app.switches["Keep Screen Awake During Session"]
        XCTAssertTrue(scrollToElement(keepAwakeSwitch, in: app))
        keepAwakeSwitch.tap()

        let keepAliveSwitch = app.switches["Keep-Alive"]
        XCTAssertTrue(scrollToElement(keepAliveSwitch, in: app))
        keepAliveSwitch.tap()
        keepAliveSwitch.tap()

        let appLockButton = app.buttons["settings.appLock"]
        XCTAssertTrue(scrollToElement(appLockButton, in: app))
        appLockButton.tap()
        XCTAssertTrue(app.navigationBars["App Lock"].waitForExistence(timeout: 5))
        app.navigationBars["App Lock"].buttons.element(boundBy: 0).tap()

        let capabilitiesButton = app.buttons["settings.capabilities"]
        XCTAssertTrue(scrollToElement(capabilitiesButton, in: app))
        capabilitiesButton.tap()
        XCTAssertTrue(app.navigationBars["Capabilities"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "settings.capability.remoteFiles").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Ready"].waitForExistence(timeout: 5))
        app.navigationBars["Capabilities"].buttons.element(boundBy: 0).tap()

        let diagnosticsButton = app.buttons["settings.diagnostics"]
        XCTAssertTrue(scrollToElement(diagnosticsButton, in: app))
        diagnosticsButton.tap()
        XCTAssertTrue(app.navigationBars["Diagnostics"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Share App Diagnostics"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Delete Local Diagnostics"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOnboardingDemoModeSeedsFakeDataAndAvoidsLiveSSH() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let demoButton = app.buttons["onboarding.demoMode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()

        XCTAssertTrue(app.staticTexts["Demo Mode"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Open Demo Server to try the terminal, Files, transfers and forwards. Live SSH is off."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Demo Server"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Demo Workspace"].waitForExistence(timeout: 5))

        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))
        XCTAssertFalse(app.buttons["knownHostsPrompt.trust"].waitForExistence(timeout: 2))
    }

    /// The live tests rely on this check. The demo server shows without a real one that it looks at the name.
    @MainActor
    func testTerminalReadinessNeedsTheRequestedServer() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let demoButton = app.buttons["onboarding.demoMode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()
        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))

        XCTAssertTrue(waitForTerminalReady(named: "Demo Server", in: app, timeout: 15))
        XCTAssertFalse(waitForTerminalReady(named: "Another Server", in: app, timeout: 2))

        // The end of the shell shows the same recovery button as a lost connection.
        app.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch.tap()
        XCTAssertTrue(waitForKeyboard(true, in: app))
        app.typeText("exit\n")
        XCTAssertTrue(terminalReconnectButton(in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(waitForTerminalReady(named: "Demo Server", in: app, timeout: 2))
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
        let terminal = app.textViews["demoTerminal.screen"]
        guard waitForValue("focused", on: terminal) else {
            XCTFail("Terminal did not gain keyboard focus")
            return
        }

        let extraKeys = app.descendants(matching: .any)
            .matching(identifier: "terminal.extraKeys")
            .firstMatch
        XCTAssertTrue(extraKeys.waitForExistence(timeout: 5))
        extraKeys.swipeLeft()
        extraKeys.swipeRight()
        guard waitForValue("focused", on: terminal) else {
            XCTFail("Scrolling extra keys dismissed terminal keyboard focus")
            return
        }

        let controlButton = app.buttons["Control"]
        XCTAssertTrue(controlButton.waitForExistence(timeout: 5))

        controlButton.tap()
        XCTAssertTrue(waitForValue("armed", on: controlButton))
        guard waitForValue("focused", on: terminal) else {
            XCTFail("Terminal lost keyboard focus after arming Control")
            return
        }

        app.typeText("c")
        XCTAssertTrue(waitForValue("inactive", on: controlButton))
    }

    @MainActor
    func testHeldTerminalTextStaysPrivateUntilRevealed() throws {
        let app = configuredApp(directImport: false)
        app.launchArguments += ["-TERMEX_UI_TEST_DEMO_ROOT"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))

        let demoServer = app.buttons["root.server.Demo Server"].firstMatch
        guard scrollToElement(demoServer, in: app) else { return XCTFail("Could not find the demo server") }
        demoServer.press(forDuration: 0.6)
        let edit = app.buttons["Edit Server"].firstMatch
        guard edit.waitForExistence(timeout: 5) else { return XCTFail("Could not edit the demo server") }
        edit.tap()
        let form = app.collectionViews.containing(.textField, identifier: "editServer.name").firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        let advanced = app.buttons["Advanced terminal options"].firstMatch
        for _ in 0..<12 where !advanced.isHittable { form.swipeUp() }
        guard advanced.isHittable else { return XCTFail("Could not open the advanced terminal options") }
        advanced.tap()
        let lineMode = app.switches["Force Line Mode"].firstMatch
        for _ in 0..<8 where !lineMode.isHittable { form.swipeUp() }
        guard lineMode.isHittable else { return XCTFail("Could not enable Force Line Mode") }
        if lineMode.value as? String != "1" { lineMode.tap() }
        app.buttons["editServer.save"].tap()
        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))
        XCTAssertTrue(waitForTerminalReady(named: "Demo Server", in: app, timeout: 15))

        let terminal = app.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch
        terminal.tap()
        XCTAssertTrue(waitForKeyboard(true, in: app))
        let message = "echo fixture-probe"
        app.typeText(message)

        // Holding input shows the generic status. Cancelling the reveal gesture leaves the text private.
        let status = app.staticTexts["terminal.extraKeys.lineMode"].firstMatch
        let reveal = app.buttons["terminal.extraKeys.heldTextToggle"].firstMatch
        let preview = app.staticTexts["terminal.extraKeys.heldText"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "Line mode: holding input, sent on Return")
        guard reveal.waitForExistence(timeout: 5) else { return XCTFail("Missing held text toggle") }
        XCTAssertFalse(preview.exists)
        reveal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.3, thenDragTo: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        )
        XCTAssertFalse(preview.exists)

        // Revealing is deliberate. Closing the preview keeps the held line across keyboard focus changes.
        reveal.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, message)
        reveal.tap()
        XCTAssertFalse(preview.exists)
        let hideKeyboard = app.buttons["terminal.extraKey.hideKeyboard"].firstMatch
        XCTAssertTrue(hideKeyboard.waitForExistence(timeout: 5))
        hideKeyboard.tap()
        XCTAssertTrue(waitForKeyboard(false, in: app))
        terminal.tap()
        XCTAssertTrue(waitForKeyboard(true, in: app))
        XCTAssertFalse(preview.exists)
        XCTAssertEqual(status.label, "Line mode: holding input, sent on Return")

        // A press that is held and lifted on the button counts once. Text that is shown stays through a focus change.
        reveal.press(forDuration: 1)
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, message)
        hideKeyboard.tap()
        XCTAssertTrue(waitForKeyboard(false, in: app))
        XCTAssertEqual(preview.label, message)
        terminal.tap()
        XCTAssertTrue(waitForKeyboard(true, in: app))
        XCTAssertEqual(preview.label, message)

        // Return releases the line and removes both its preview and its reveal control.
        app.typeText("\n")
        XCTAssertTrue(waitForVisibility(of: reveal, visible: false))
        XCTAssertFalse(preview.exists)
        XCTAssertEqual(status.label, "Line mode: input sent on Return")

        // The next line starts private, although the one before it was shown.
        app.typeText("fixture-next")
        XCTAssertTrue(waitForVisibility(of: reveal, visible: true))
        XCTAssertEqual(reveal.label, "Show Text")
        XCTAssertFalse(preview.exists)
    }

    @MainActor
    func testTransferBadgeOpensTransfersSheetWhenSeeded() throws {
        let app = configuredApp(directImport: false)
        enableSeededTransfers(in: app)
        app.launchArguments += ["-TERMEX_UI_TEST_DEMO_ROOT"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))

        let badge = app.buttons["transfers.toolbarBadge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        badge.tap()

        XCTAssertTrue(app.buttons["transfers.done"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["upload-demo.bin"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Verified"].waitForExistence(timeout: 5))

        app.buttons["transfers.done"].tap()
        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))

        XCTAssertTrue(waitForFilesProgress(in: app, timeout: 8))
        openTransferQueue(in: app)

        XCTAssertTrue(app.staticTexts["upload-demo.bin"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTransferProgressAccessibilityOpensDetailsWhenSeeded() throws {
        let app = configuredApp(directImport: false)
        enableSeededTransfers(in: app)
        app.launchArguments += ["-TERMEX_UI_TEST_DEMO_ROOT"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))
        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))

        XCTAssertTrue(waitForFilesProgress(in: app, timeout: 8))

        openTransferQueue(in: app)

        XCTAssertTrue(app.staticTexts["upload-demo.bin"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDemoServerEnablesTransferChrome() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let demoButton = app.buttons["onboarding.demoMode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()

        let demoServerRow = app.buttons["root.server.Demo Server"]
        XCTAssertTrue(demoServerRow.waitForExistence(timeout: 5))
        demoServerRow.tap()

        // Demo mode runs against the on-device demo server, so transfers work.
        openFilesMenu(in: app)
        let upload = app.buttons["terminal.transfer.upload"]
        let download = app.buttons["terminal.transfer.download"]
        XCTAssertTrue(upload.waitForExistence(timeout: 5))
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        XCTAssertTrue(upload.isEnabled)
        XCTAssertTrue(download.isEnabled)
    }

    @MainActor
    func testDemoServerRunsTerminalFilesTransfersAndForwards() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let demoButton = app.buttons["onboarding.demoMode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()
        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))
        attachScreenshot(of: app, named: "demo-terminal")

        // Terminal writes into the demo server filesystem.
        let terminal = app.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch
        terminal.tap()
        XCTAssertTrue(waitForKeyboard(true, in: app))
        app.typeText("echo from demo > hello.txt\n")

        // Files (SFTP) shows the seeded files and the one the shell just wrote.
        openFilesMenu(in: app)
        let files = app.buttons["terminal.transfer.download"]
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(files.isEnabled)
        files.tap()
        XCTAssertTrue(app.staticTexts["README.md"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["hello.txt"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "demo-files")

        // Download a file through the transfer engine.
        app.staticTexts["backups"].tap()
        let archive = app.staticTexts["site-backup-2026-09-30.tar.gz"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.swipeRight()
        // Scope to the Files list: the terminal behind the sheet also has a Download button.
        let download = app.collectionViews.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        download.tap()
        XCTAssertTrue(app.staticTexts["remoteFiles.transferNotice"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "demo-download-queued")
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        openTransferQueue(in: app)
        XCTAssertTrue(app.staticTexts["site-backup-2026-09-30.tar.gz"].waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "demo-transfers")
        XCTAssertTrue(app.staticTexts["Verified"].waitForExistence(timeout: 15))
        app.buttons["transfers.done"].tap()

        // The configured 8080 forward is active and its web preview loads.
        let forwards = app.buttons["terminal.portForwards"]
        XCTAssertTrue(forwards.waitForExistence(timeout: 5))
        forwards.tap()
        let preview = app.buttons["Preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "demo-forwards")
        preview.tap()
        let page = app.webViews.firstMatch.staticTexts["Demo API"]
        let loaded = page.waitForExistence(timeout: 15)
        attachScreenshot(of: app, named: "demo-forward-preview")
        XCTAssertTrue(loaded)
    }

    @MainActor
    func testDemoDownloadOfExistingFileAsksBeforeReplacing() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let demoButton = app.buttons["onboarding.demoMode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()
        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))

        let promptTitle = app.staticTexts["transfers.overwrite.title"]
        let archiveName = "site-backup-2026-09-30.tar.gz"
        let verified = app.staticTexts.matching(NSPredicate(format: "label == 'Verified'"))

        // Queue the same file twice; the second finds the first's copy in
        // Downloads and prompts over Files. Swiping it away cancels only that one.
        openDemoBackups(in: app)
        downloadDemoFile(archiveName, in: app)
        downloadDemoFile(archiveName, in: app)
        XCTAssertTrue(promptTitle.waitForExistence(timeout: 20))
        attachScreenshot(of: app, named: "demo-overwrite-over-files")
        // swipeDown() on the short title barely moves; drag the sheet off screen.
        let dragStart = promptTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        dragStart.press(
            forDuration: 0.05,
            thenDragTo: dragStart.withOffset(CGVector(dx: 0, dy: 600)),
            withVelocity: .fast,
            thenHoldForDuration: 0
        )
        XCTAssertTrue(waitForVisibility(of: promptTitle, visible: false))
        XCTAssertTrue(app.staticTexts["/home/demo/backups"].waitForExistence(timeout: 5))

        // The queue is still alive: the next conflict prompts, Rename keeps both.
        downloadDemoFile(archiveName, in: app)
        XCTAssertTrue(promptTitle.waitForExistence(timeout: 10))
        app.buttons["transfers.overwrite.rename"].tap()
        XCTAssertTrue(waitForVisibility(of: promptTitle, visible: false))
        app.buttons["Done"].firstMatch.tap()
        openTransferQueue(in: app)
        XCTAssertTrue(app.staticTexts["Cancelled"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForCount(of: verified, toEqual: 2, timeout: 20))

        // Retrying the cancelled download prompts over Transfers; Overwrite runs it.
        app.buttons["Retry"].firstMatch.tap()
        XCTAssertTrue(promptTitle.waitForExistence(timeout: 10))
        attachScreenshot(of: app, named: "demo-overwrite-over-transfers")
        app.buttons["transfers.overwrite.overwrite"].tap()
        XCTAssertTrue(waitForVisibility(of: promptTitle, visible: false))
        XCTAssertTrue(waitForCount(of: verified, toEqual: 3, timeout: 20))
        attachScreenshot(of: app, named: "demo-overwrite-transfers")
    }

    @MainActor
    func testDeletingARemoteFileAsksFirst() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        let demoButton = app.buttons["onboarding.demoMode"]
        XCTAssertTrue(demoButton.waitForExistence(timeout: 10))
        demoButton.tap()
        XCTAssertTrue(openDemoServerTerminalFromRoot(in: app))
        openDemoBackups(in: app)

        let name = "site-backup-2026-09-30.tar.gz"
        let file = app.staticTexts[name]
        let question = app.staticTexts["Delete \(name)?"]
        let rowAction = app.collectionViews.buttons["Delete"].firstMatch
        func askToDelete() {
            XCTAssertTrue(file.waitForExistence(timeout: 5))
            file.swipeLeft()
            XCTAssertTrue(rowAction.waitForExistence(timeout: 5))
            rowAction.tap()
            XCTAssertTrue(question.waitForExistence(timeout: 5), "The file was deleted without a question")
        }

        askToDelete()
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.waitForExistence(timeout: 2) {
            cancel.tap()
        } else {
            // As a popover the question has no Cancel button; a tap beside it closes it.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        }
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertFalse(file.waitForNonExistence(timeout: 1), "Cancel deleted the file")

        askToDelete()
        // The button of the row goes away first, so that the tap reaches the one in the question.
        _ = rowAction.waitForNonExistence(timeout: 3)
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(file.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func openDemoBackups(in app: XCUIApplication) {
        openFilesMenu(in: app)
        let files = app.buttons["terminal.transfer.download"]
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(files.isEnabled)
        files.tap()
        let backups = app.staticTexts["backups"]
        XCTAssertTrue(backups.waitForExistence(timeout: 10))
        backups.tap()
    }

    @MainActor
    private func downloadDemoFile(_ name: String, in app: XCUIApplication) {
        let file = app.staticTexts[name]
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.swipeRight()
        // Scope to the Files list: the terminal behind the sheet also has a Download button.
        let download = app.collectionViews.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        download.tap()
    }

    @MainActor
    private func waitForCount(of query: XCUIElementQuery, toEqual count: Int, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "count == %d", count)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: query)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // TEST_RUNNER_TERMEX_SCREENSHOT_DIR on xcodebuild also saves a PNG copy.
        if let directory = ProcessInfo.processInfo.environment["TERMEX_SCREENSHOT_DIR"], !directory.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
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

        let commandField = snippetCommandInput(in: app)
        XCTAssertTrue(commandField.waitForExistence(timeout: 5))
        commandField.clearAndTypeText("ls -la")

        app.buttons["snippetEditor.save"].tap()

        let originalCell = snippetRow(named: "List root", in: app)
        assertSnippetRow(named: "List root", hasCommand: "ls -la", in: app)

        originalCell.swipeRight()
        let duplicateButton = app.buttons["Duplicate"]
        XCTAssertTrue(duplicateButton.waitForExistence(timeout: 5))
        duplicateButton.tap()
        assertSnippetRow(named: "List root Copy", hasCommand: "ls -la", in: app)

        originalCell.swipeLeft()
        let editButton = app.buttons["Edit"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 5))
        editButton.tap()

        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.clearAndTypeText("List home")
        app.buttons["snippetEditor.save"].tap()

        assertSnippetRow(named: "List home", hasCommand: "ls -la", in: app)
        assertSnippetRow(named: "List root Copy", hasCommand: "ls -la", in: app)
        XCTAssertFalse(originalCell.exists, "The rename left a row with the old name")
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
        let settingsBackButton = app.navigationBars["Settings"].buttons.element(boundBy: 0)
        XCTAssertTrue(settingsBackButton.waitForExistence(timeout: 5))
        settingsBackButton.tap()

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
    func testExtraKeySettingsNameTheSwitchesAndHideThePreview() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        skipOnboarding(in: app)
        openSettings(in: app)

        let extraKeysButton = app.buttons["settings.extraKeys"]
        XCTAssertTrue(scrollToElement(extraKeysButton, in: app))
        extraKeysButton.tap()

        XCTAssertTrue(app.staticTexts["Accessory Bar Preview"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["terminal.extraKeys"].exists)
        XCTAssertFalse(app.buttons["terminal.extraKey.hideKeyboard"].exists)

        let standardPreset = app.buttons["settings.extraKeys.preset.standard"]
        XCTAssertTrue(scrollToElement(standardPreset, in: app))
        standardPreset.tap()

        for (key, name) in [("up", "Arrow Up"), ("pipe", "Pipe")] {
            let keySwitch = app.switches.matching(identifier: "settings.extraKeys.toggle.\(key)").firstMatch
            XCTAssertTrue(scrollToElement(keySwitch, in: app), key)
            XCTAssertEqual(keySwitch.label, name)
            XCTAssertTrue(waitForValue("1", on: keySwitch))
        }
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
        confirmDisconnectIfAsked(in: app)
        XCTAssertTrue(app.navigationBars["Termex"].waitForExistence(timeout: 10))

        let workspaceButton = app.buttons["Workspace"]
        XCTAssertTrue(scrollToElement(workspaceButton, in: app))
        workspaceButton.tap()

        let addSessionButton = app.buttons.matching(identifier: "workspace.addSessionToolbar").firstMatch
        XCTAssertTrue(addSessionButton.waitForExistence(timeout: 5))
        addSessionButton.tap()

        let serverButton = app.buttons["workspace.server.\(serverName)"]
        XCTAssertTrue(serverButton.waitForExistence(timeout: 5))
        serverButton.tap()

        let closeButton = app.buttons["terminal.pane.close"]
        XCTAssertTrue(closeButton.waitForExistence(timeout: 20))
        closeButton.tap()
        confirmDisconnectIfAsked(in: app)

        XCTAssertTrue(addSessionButton.waitForExistence(timeout: 5))
        XCTAssertFalse(closeButton.exists)
    }

    @MainActor
    func testPersistentTmuxIsOnByDefaultOnFinish() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: "Tmux Requirement",
            host: "example.invalid",
            port: "22",
            username: "termex"
        )

        let passwordField = app.secureTextFields["Enter password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.clearAndTypeText("secret")
        dismissOnboardingKeyboard(in: app)

        app.buttons["onboarding.connection.continue"].tap()

        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
        XCTAssertEqual(tmuxSwitch.value as? String, "1")
    }

    @MainActor
    private func configuredApp(
        directImport: Bool = true,
        keyName: String? = nil,
        keyText: String? = nil,
        certificate: LiveSSHCertificateConfiguration? = nil
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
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
        app.launchArguments = arguments
        app.launchEnvironment["TERMEX_UI_TEST_KEY_NAME"] = keyName ?? runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_KEY_NAME") ?? fixtureKeyName
        app.launchEnvironment["TERMEX_UI_TEST_KEY_TEXT"] = keyText ?? runtimeConfigurationValue(forKey: "TERMEX_UI_TEST_KEY_TEXT") ?? Self.fixtureKeyText
        if let certificate {
            app.launchEnvironment.merge(certificate.launchEnvironment) { _, resolved in resolved }
        }
        return app
    }

    @MainActor
    private func enableSeededTransfers(in app: XCUIApplication) {
        app.launchArguments += [seededTransfersArgument]
        app.launchEnvironment["TERMEX_UI_TEST_SEED_TRANSFERS"] = "1"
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
        let demoButton = app.buttons["onboarding.demoMode"]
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

        let uiTestDemoButton = app.buttons["root.openDemoTerminal"].firstMatch
        if scrollToElement(uiTestDemoButton, in: app, maxScrolls: 8) {
            uiTestDemoButton.tap()
        } else {
            let toolsDemoButton = app.buttons["root.demoTerminal"].firstMatch
            let labeledDemoButton = app.buttons["Demo Terminal"].firstMatch
            if scrollToElement(toolsDemoButton, in: app, maxScrolls: 8) {
                toolsDemoButton.tap()
            } else {
                XCTAssertTrue(scrollToElement(labeledDemoButton, in: app, maxScrolls: 8))
                labeledDemoButton.tap()
            }
        }

        XCTAssertTrue(app.navigationBars["Demo Terminal"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func openDemoServerTerminalFromRoot(in app: XCUIApplication) -> Bool {
        let demoServerRow = app.buttons["root.server.Demo Server"]
        guard demoServerRow.waitForExistence(timeout: 5) else {
            return false
        }
        for _ in 0..<3 where demoServerRow.frame.maxY > app.frame.maxY - 140 {
            app.collectionViews.firstMatch.swipeUp()
        }
        guard tapWhenHittable(demoServerRow, in: app, timeout: 5) else {
            return false
        }

        let terminalSurface = app.descendants(matching: .any)
            .matching(identifier: "terminal.screen")
            .firstMatch
        return terminalSurface.waitForExistence(timeout: 10)
    }

    @MainActor
    private func openFilesMenu(in app: XCUIApplication) {
        let menu = app.buttons["terminal.files.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
    }

    /// The progress ring is drawn inside the Files control; it reports itself through the control's value.
    /// The value is empty again as soon as the work ends, so wait for it only with the seeded transfer.
    @MainActor
    private func waitForFilesProgress(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let menu = app.buttons["terminal.files.menu"]
        guard menu.waitForExistence(timeout: timeout) else { return false }
        let active = NSPredicate(format: "value CONTAINS 'Transfer'")
        let expectation = XCTNSPredicateExpectation(predicate: active, object: menu)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func openTransferQueue(in app: XCUIApplication) {
        let transfersDone = app.buttons["transfers.done"]
        // A sheet that is still closing covers the Files control.
        let menu = app.buttons["terminal.files.menu"]
        let uncovered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND isHittable == true"), object: menu
        )
        _ = XCTWaiter().wait(for: [uncovered], timeout: 5)
        for _ in 0..<3 where !transfersDone.exists {
            openFilesMenu(in: app)
            let queue = app.buttons["terminal.transfer.queue"]
            if queue.waitForExistence(timeout: 3) {
                queue.tap()
            }
            if transfersDone.waitForExistence(timeout: 3) {
                break
            }
        }
        XCTAssertTrue(transfersDone.exists, "The transfer queue did not open")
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
        XCTAssertTrue(tapWhenHittable(addLaterButton, in: app, timeout: 10))

        let rootNavBar = app.navigationBars["Termex"]
        XCTAssertTrue(rootNavBar.waitForExistence(timeout: 10))

        let toolbarButton = app.buttons["root.addMenu"].firstMatch
        XCTAssertTrue(tapWhenHittable(toolbarButton, in: app, timeout: 5))

        let addServerMenuItem = app.buttons["root.addServer"].firstMatch
        XCTAssertTrue(addServerMenuItem.waitForExistence(timeout: 5))
        addServerMenuItem.tap()

        XCTAssertTrue(app.navigationBars["Add Server"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func dismissEditServerKeyboard(in app: XCUIApplication) {
        let doneButton = app.buttons["editServer.keyboardDone"]
        if doneButton.waitForExistence(timeout: 2), doneButton.isHittable {
            doneButton.tap()
        }
    }

    @MainActor
    private func tapEditServerKeyboardNext(in app: XCUIApplication) {
        let nextButton = app.buttons["editServer.keyboardNext"]
        XCTAssertTrue(nextButton.waitForExistence(timeout: 2))
        nextButton.tap()
    }

    @MainActor
    private func dismissSystemPasswordSavePromptIfNeeded(in app: XCUIApplication, timeout: TimeInterval = 2) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let authenticationServices = XCUIApplication(bundleIdentifier: "com.apple.AuthenticationServicesUI")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var containers = [app, springboard]
            if authenticationServices.state != .notRunning {
                containers.append(authenticationServices)
            }
            for title in ["Not Now", "Don't Save"] {
                for container in containers {
                    let button = container.buttons[title].firstMatch
                    if button.exists {
                        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                        return
                    }
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }

    /// Opens the file picker with a button of the form, cancels it and waits until the form is back.
    @MainActor
    private func openAndCancelDocumentPicker(
        from identifier: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let button = app.buttons[identifier].firstMatch
        XCTAssertTrue(tapWhenHittable(button, in: app, timeout: 10), "\(identifier) cannot be tapped", file: file, line: line)
        let sheet = app.otherElements["documentPicker.sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "\(identifier) opened no picker", file: file, line: line)

        XCTAssertTrue(tapDocumentPickerCancel(in: app), "The picker shows no Cancel button", file: file, line: line)
        XCTAssertTrue(
            waitForVisibility(of: sheet, visible: false, timeout: 5),
            "The picker of \(identifier) stayed open after Cancel", file: file, line: line
        )
        XCTAssertTrue(scrollToElement(button, in: app), "The form is not usable after Cancel", file: file, line: line)
    }

    /// Import Certificate adds a throwaway certificate at once. Without a key to add, Import Key opens the picker.
    @MainActor
    private func certificateImportApp() -> XCUIApplication {
        let app = configuredApp(keyText: "")
        app.launchEnvironment["TERMEX_UI_TEST_CERT_NAME"] = "Picker Certificate"
        app.launchEnvironment["TERMEX_UI_TEST_CERT_TEXT"] = MarketingScreenshotTests.demoCertificateText
        return app
    }

    @MainActor
    private func assertKeyPickerKeepsCertificate(
        importedWith certificateButton: String, keyButton: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let button = app.buttons[certificateButton].firstMatch
        XCTAssertTrue(tapWhenHittable(button, in: app, timeout: 10), "\(certificateButton) cannot be tapped", file: file, line: line)
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Picker Certificate")).firstMatch
        assertSelected(toggle, in: app, file: file, line: line)
        openAndCancelDocumentPicker(from: keyButton, in: app, file: file, line: line)
        openAndCancelDocumentPicker(from: keyButton, in: app, file: file, line: line)
        assertSelected(toggle, in: app, file: file, line: line)
    }

    /// Fills in a custom jump host with its own keys. The destination keeps its password mode, so the only lists of
    /// keys and certificates are those of the jump host.
    @MainActor
    private func openJumpHostKeyRows(in app: XCUIApplication) {
        startOnboardingSetup(in: app)
        let createJumpButton = app.buttons["onboarding.jump.mode.custom"]
        XCTAssertTrue(expandOnboardingDisclosure("onboarding.section.jumpHost", revealing: createJumpButton, in: app))
        XCTAssertTrue(tapWhenHittable(createJumpButton, in: app, timeout: 5))

        let jumpHostField = app.textFields["onboarding.jump.host"]
        XCTAssertTrue(scrollToElement(jumpHostField, in: app))
        jumpHostField.clearAndTypeText("bastion.example.invalid")
        dismissOnboardingKeyboard(in: app)

        let reuseToggle = app.switches["Use same auth + identities as destination"].firstMatch
        XCTAssertTrue(scrollToElement(reuseToggle, in: app))
        if reuseToggle.value as? String == "1" {
            // The element fills the row, and a tap on the label does not turn the switch inside it.
            let control = reuseToggle.switches.firstMatch
            (control.exists ? control : reuseToggle).tap()
        }
        let keySegments = app.segmentedControls.buttons.matching(NSPredicate(format: "label == %@", "Key"))
        let jumpKeySegment = keySegments.element(boundBy: max(0, keySegments.count - 1))
        XCTAssertTrue(tapWhenHittable(jumpKeySegment, in: app))
    }

    /// The picker belongs to another process, so its button can be listed in the app or in SpringBoard. The form
    /// behind the picker has a Cancel button too. It is listed but covered, so it must not be taken.
    @MainActor
    private func tapDocumentPickerCancel(in app: XCUIApplication, timeout: TimeInterval = 10) -> Bool {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let sheet = app.otherElements["documentPicker.sheet"]
        let titled = NSPredicate(format: "label IN %@", ["Cancel", "Close"])
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let ownButtons = [sheet, springboard].map { $0.buttons.matching(titled).firstMatch }
            let button = ownButtons.first(where: \.exists)
                ?? app.buttons.matching(titled).allElementsBoundByIndex.first(where: \.isHittable)
            if let button {
                button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        return false
    }

    /// Generates a key in a server form, which selects it there, and returns its row.
    @MainActor
    private func generateKey(named name: String, from identifier: String, in app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(tapWhenHittable(app.buttons[identifier].firstMatch, in: app, timeout: 10))
        let bar = app.navigationBars["Generate Key"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let nameField = app.textFields["Name (optional)"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(name)
        bar.buttons["Generate"].tap()
        XCTAssertTrue(bar.buttons["Done"].waitForExistence(timeout: 5))
        bar.buttons["Done"].tap()
        XCTAssertTrue(waitForVisibility(of: bar, visible: false))
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        assertSelected(toggle, in: app)
        return toggle
    }

    @MainActor
    private func assertSelected(
        _ toggle: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(scrollToElement(toggle, in: app), "The key row is missing", file: file, line: line)
        XCTAssertEqual(toggle.value as? String, "1", "The key is no longer selected", file: file, line: line)
    }

    @MainActor
    private func assertText(
        _ text: String, in identifier: String, app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let field = app.textFields[identifier]
        XCTAssertTrue(scrollToElement(field, in: app), "\(identifier) is missing", file: file, line: line)
        XCTAssertEqual(field.value as? String, text, file: file, line: line)
    }

    /// Form rows scroll under the pinned onboarding footer and still report
    /// themselves hittable there; move the row fully above the footer first.
    @MainActor
    private func scrollAboveOnboardingFooter(_ element: XCUIElement, footer: XCUIElement, in app: XCUIApplication) {
        let form = app.collectionViews.firstMatch
        for _ in 0..<6 where element.frame.maxY > footer.frame.minY - 8 {
            let start = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            let end = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }

    /// An imported key or certificate in the first-run setup. It is a toggle row, whose label is the
    /// item's name, a comma and its type.
    @MainActor
    private func importedItem(named name: String, in app: XCUIApplication) -> XCUIElement {
        app.switches
            .matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ","))
            .firstMatch
    }

    @MainActor
    private func assertImportedItemSelected(
        named name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let item = importedItem(named: name, in: app)
        XCTAssertTrue(
            item.waitForExistence(timeout: 5) || scrollToElement(item, in: app),
            "\(name) is not listed", file: file, line: line
        )
        XCTAssertTrue(waitForValue("1", on: item), "\(name) is not selected", file: file, line: line)
    }

    @MainActor
    private func onboardingDestinationImportKeyButton(in app: XCUIApplication) -> XCUIElement {
        onboardingButton(identifier: "onboarding.importKey.destination", label: "Import Key", in: app)
    }

    @MainActor
    private func onboardingDestinationImportCertificateButton(in app: XCUIApplication) -> XCUIElement {
        onboardingButton(identifier: "onboarding.importCertificate.destination", label: "Import Certificate", in: app)
    }

    @MainActor
    private func onboardingButton(identifier: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let identified = app.buttons[identifier].firstMatch
        if identified.exists || identified.isHittable {
            return identified
        }
        return app.buttons[label].firstMatch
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
    private func startOnboardingSetup(in app: XCUIApplication) {
        let nameField = app.textFields["onboarding.connection.name"]
        if nameField.exists {
            return
        }

        let startButton = app.buttons["onboarding.startSetup"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 10))

        let deadline = Date().addingTimeInterval(10)
        repeat {
            if startButton.isHittable {
                startButton.tap()
            }
            if nameField.waitForExistence(timeout: 2) {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline

        XCTFail("Onboarding setup form did not appear.")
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
        clearAndType(name, in: nameField, app: app)

        let hostField = app.textFields["onboarding.connection.host"]
        XCTAssertTrue(hostField.exists)
        clearAndType(host, in: hostField, app: app)

        let portField = app.textFields["onboarding.connection.port"]
        XCTAssertTrue(portField.exists)
        clearAndType(port, in: portField, app: app)

        let usernameField = app.textFields["onboarding.connection.username"]
        XCTAssertTrue(usernameField.exists)
        clearAndType(username, in: usernameField, app: app)

        dismissOnboardingKeyboard(in: app)
    }

    @MainActor
    private func clearAndType(_ text: String, in field: XCUIElement, app: XCUIApplication) {
        // The number pad of the port field keeps the focus, and a tap on the next
        // field does not take it. Dismiss that keyboard before the next field.
        if app.keyboards.element.exists {
            dismissOnboardingKeyboard(in: app)
        }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !app.keyboards.element.waitForExistence(timeout: 1) {
            field.tap()
            _ = app.keyboards.element.waitForExistence(timeout: 1)
        }
        if let stringValue = field.value as? String, !stringValue.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: stringValue.count))
        }
        field.typeText(text)
    }

    @MainActor
    private func dismissOnboardingKeyboard(in app: XCUIApplication) {
        let doneButton = app.buttons["onboarding.keyboardDone"]
        if doneButton.waitForExistence(timeout: 2), doneButton.isHittable {
            doneButton.tap()
        }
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
        startOnboardingSetup(in: app)

        fillConnectionDetails(
            in: app,
            name: serverName,
            host: live.host,
            port: live.port,
            username: live.username
        )

        let keySegment = app.segmentedControls.buttons["Key"]
        XCTAssertTrue(keySegment.waitForExistence(timeout: 5))
        XCTAssertFalse(app.segmentedControls.buttons["Auto"].exists)
        keySegment.tap()

        let importButton = onboardingDestinationImportKeyButton(in: app)
        XCTAssertTrue(scrollToElement(importButton, in: app))
        importButton.tap()

        assertImportedItemSelected(named: live.keyName, in: app)

        app.buttons["onboarding.connection.continue"].tap()

        setPersistentTmux(persistentTmux, in: app)

        XCTAssertTrue(tapCreateServer(in: app))

        trustAllHostPrompts(in: app)
    }

    /// The switch is on by default, so it has to be turned off as well as on.
    @MainActor
    private func setPersistentTmux(_ enabled: Bool, in app: XCUIApplication) {
        let tmuxSwitch = app.switches["onboarding.tmux.enabled"]
        XCTAssertTrue(tmuxSwitch.waitForExistence(timeout: 5))
        let wanted = enabled ? "1" : "0"
        if tmuxSwitch.value as? String != wanted {
            scrollAboveOnboardingFooter(tmuxSwitch, footer: app.buttons["onboarding.createServer"], in: app)
            // The element fills the row, and a tap on the label does not turn the switch inside it.
            let control = tmuxSwitch.switches.firstMatch
            (control.exists ? control : tmuxSwitch).tap()
        }
        XCTAssertTrue(waitForValue(wanted, on: tmuxSwitch))
    }

    @MainActor
    private func trustAllHostPrompts(in app: XCUIApplication, maxPrompts: Int = 3) {
        for index in 0..<maxPrompts {
            let timeout: TimeInterval = index == 0 ? 8 : 2
            guard tapKnownHostsTrustButton(in: app, timeout: timeout) else {
                return
            }
        }
    }

    @MainActor
    private func tapKnownHostsTrustButton(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let trustButton = app.buttons["knownHostsPrompt.trust"]
        guard trustButton.waitForExistence(timeout: timeout) else { return false }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if trustButton.exists, trustButton.isHittable {
                trustButton.tap()
                return true
            }

            let frame = trustButton.frame
            if trustButton.exists, !frame.isEmpty, app.frame.intersects(frame) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
                    .tap()
                return true
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        return false
    }

    @MainActor
    private func tapCreateServer(in app: XCUIApplication, timeout: TimeInterval = 8) -> Bool {
        let createButton = app.buttons["onboarding.createServer"].firstMatch
        guard createButton.waitForExistence(timeout: 5) else { return false }
        if tapWhenHittable(createButton, in: app, timeout: timeout) {
            return true
        }

        let deadline = Date().addingTimeInterval(3)
        let scrollables = [
            app.tables.firstMatch,
            app.collectionViews.firstMatch,
            app.scrollViews.firstMatch
        ].filter { $0.exists }

        while Date() < deadline {
            if createButton.exists, createButton.isHittable {
                createButton.tap()
                return true
            }

            let frame = createButton.frame
            if createButton.exists, !frame.isEmpty, app.frame.intersects(frame) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
                    .tap()
                RunLoop.current.run(until: Date().addingTimeInterval(0.4))

                let terminalVisible = app.descendants(matching: .any)
                    .matching(identifier: "terminal.screen")
                    .firstMatch
                    .exists
                if !createButton.exists || app.buttons["terminal.disconnect"].exists || terminalVisible {
                    return true
                }
            }

            if scrollables.isEmpty {
                app.swipeUp()
            } else {
                scrollables.forEach { $0.swipeUp() }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        return false
    }

    /// A shell without tmux asks first. The button behind the question has the same label.
    @MainActor
    private func confirmDisconnectIfAsked(in app: XCUIApplication) {
        let confirm = app.buttons
            .matching(NSPredicate(format: "label == 'Disconnect' AND identifier != 'terminal.disconnect'"))
            .firstMatch
        if confirm.waitForExistence(timeout: 3) {
            confirm.tap()
        }
    }

    @MainActor
    private func waitForTerminalClosed(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let disconnectGone = !app.buttons["terminal.disconnect"].exists
            let terminalGone = !app.descendants(matching: .any).matching(identifier: "terminal.screen").firstMatch.exists
            let rootVisible = app.buttons["root.addMenu"].exists || app.navigationBars["Termex"].exists
            if disconnectGone, terminalGone, rootVisible {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }

        print("waitForTerminalClosed timed out. App hierarchy:\n\(app.debugDescription)")
        return false
    }

    @MainActor
    private func expandOnboardingDisclosure(
        _ identifier: String,
        revealing target: XCUIElement,
        in app: XCUIApplication,
        timeout: TimeInterval = 5
    ) -> Bool {
        if target.exists {
            return true
        }

        let disclosure = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if target.exists {
                return true
            }
            if disclosure.exists, disclosure.isHittable {
                disclosure.tap()
            } else {
                _ = scrollToElement(disclosure, in: app, maxScrolls: 1)
            }
            if target.waitForExistence(timeout: 0.3) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        return target.exists
    }

    @MainActor
    private func terminalReconnectButton(in app: XCUIApplication) -> XCUIElement {
        app.buttons
            .matching(NSPredicate(format: "label IN %@", TerminalReadiness.reconnectLabels))
            .firstMatch
    }

    @MainActor
    private func waitForTerminalReady(
        named name: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> Bool {
        // The bar of a terminal is titled with its server, so another server's button does not count.
        let closeButton = app.navigationBars[name].buttons["terminal.disconnect"]
        let reconnectButton = terminalReconnectButton(in: app)
        let errorSheet = app.navigationBars["Connection Error"]
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            // Read before the failures, so that one that appears in between still counts.
            let closeLabel = closeButton.exists ? closeButton.label : nil
            let seen = TerminalReadiness(
                showsConnectionError: errorSheet.exists,
                offersReconnect: reconnectButton.exists,
                closeLabel: closeLabel
            )
            switch seen.state {
            case .ready:
                return true
            case .failed:
                return false
            case .waiting:
                RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            }
        }

        print("waitForTerminalReady timed out for \(name). App hierarchy:\n\(app.debugDescription)")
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

        for _ in 0..<maxScrolls {
            if element.isHittable {
                return true
            }
            if let scrollable {
                scrollable.swipeDown()
            } else {
                app.swipeDown()
            }
        }

        return element.waitForExistence(timeout: 2) && element.isHittable
    }

    @MainActor
    private func snippetRow(named name: String, in app: XCUIApplication) -> XCUIElement {
        app.cells.containing(.staticText, identifier: name).firstMatch
    }

    /// Looks for the command inside the named row only. The row ends with it, after the two modes.
    @MainActor
    private func assertSnippetRow(
        named name: String, hasCommand command: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let row = snippetRow(named: name, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(name) is missing", file: file, line: line)
        let text = row.descendants(matching: .any)
            .matching(NSPredicate(format: "label ENDSWITH %@", " · " + command))
            .firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5), "\(name) lost its command", file: file, line: line)
    }

    @MainActor
    private func snippetCommandInput(in app: XCUIApplication) -> XCUIElement {
        let textField = app.textFields["snippetEditor.command"]
        if textField.exists {
            return textField
        }
        return app.textViews["snippetEditor.command"]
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

    @discardableResult
    private func focusForTyping() -> Bool {
        if waitForKeyboardFocus(timeout: 0.15) {
            return true
        }

        for _ in 0..<4 {
            tapIfPossible()
            if waitForKeyboardFocus(timeout: 0.2) {
                return true
            }

            coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if waitForKeyboardFocus(timeout: 0.2) {
                return true
            }
        }
        return false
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
