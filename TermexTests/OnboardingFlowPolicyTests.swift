import SSHCore
import SwiftData
import XCTest
@testable import Termex

private actor ProbeTimeoutRecorder {
    private(set) var timeouts: SSHConnectionTimeouts?

    func record(_ value: SSHConnectionTimeouts) {
        timeouts = value
    }
}

private actor ProbeRouteRecorder {
    private(set) var authentication: SSHAuthentication?
    private(set) var hops: [SSHProxyHop] = []

    func record(_ authentication: SSHAuthentication, hops: [SSHProxyHop]) {
        self.authentication = authentication
        self.hops = hops
    }
}

@MainActor
private final class PromptRecorder {
    var keychainIDs: [String] = []
}

final class OnboardingFlowPolicyTests: XCTestCase {
    func testBaseStepsStayCompact() {
        XCTAssertEqual(OnboardingFlowPolicy.baseSteps, [.welcome, .server, .finish])
    }

    func testAdvancedSettingsDoNotAddSteps() {
        XCTAssertEqual(OnboardingFlowPolicy.baseSteps.count, 3)
    }

    func testBackAndNextFollowCompactFlow() {
        XCTAssertEqual(OnboardingFlowPolicy.next(after: .welcome), .server)
        XCTAssertEqual(OnboardingFlowPolicy.next(after: .server), .finish)
        XCTAssertNil(OnboardingFlowPolicy.next(after: .finish))

        XCTAssertEqual(OnboardingFlowPolicy.previous(before: .finish), .server)
        XCTAssertEqual(OnboardingFlowPolicy.previous(before: .server), .welcome)
        XCTAssertNil(OnboardingFlowPolicy.previous(before: .welcome))
    }

    func testProbeOutcomeDoesNotMutateDraftOrBlockCreate() {
        let draft = OnboardingServerDraft(
            name: "Probe Test",
            hostname: "127.0.0.1",
            port: 22,
            username: "termex",
            password: "secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil
        )
        let original = draft

        for status in [
            OnboardingSSHProbeStatus.success("Connection test succeeded."),
            OnboardingSSHProbeStatus.failure("Connection test failed.")
        ] {
            XCTAssertFalse(status.isTesting)
            XCTAssertEqual(draft, original)
        }
    }

    @MainActor
    func testProbeAllowsAsMuchTimeAsARealConnection() async throws {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let draft = OnboardingServerDraft(
            name: "Probe Test",
            hostname: "server.example",
            port: 22,
            username: "termex",
            password: "secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil
        )
        let recorder = ProbeTimeoutRecorder()
        let transport = SSHTransportAdapter(
            openShell: { _, _, _, _, _, timeouts, _, _, _, _, _ in
                await recorder.record(timeouts)
                throw CancellationError()
            },
            disconnect: { _ in },
            startForward: { _, _, _, _, _, _, _ in throw CancellationError() },
            stopForward: { _, _ in },
            checkForward: { _, _ in false },
            setNetworkPolicy: { _ in }
        )

        try? await OnboardingSSHProbe.run(draft: draft, modelContext: ModelContext(container), transport: transport)

        let timeouts = await recorder.timeouts
        XCTAssertEqual(timeouts, SSHConnectionTimeouts.default)
    }

    func testAuthenticationValidationRequiresKeyForKeyMode() {
        XCTAssertEqual(
            OnboardingAuthenticationValidation.message(
                authMode: .key,
                password: "",
                selectedKeyIDs: []
            ),
            "Key auth requires at least one selected or imported key."
        )
        XCTAssertNil(
            OnboardingAuthenticationValidation.message(
                authMode: .key,
                password: "",
                selectedKeyIDs: ["key-1"]
            )
        )
    }

    func testAuthenticationValidationRequiresEitherSecretForAutoMode() {
        XCTAssertEqual(
            OnboardingAuthenticationValidation.message(
                authMode: .auto,
                password: "",
                selectedKeyIDs: []
            ),
            "Auto auth requires a password or at least one selected/imported key."
        )
        XCTAssertNil(
            OnboardingAuthenticationValidation.message(
                authMode: .auto,
                password: "secret",
                selectedKeyIDs: []
            )
        )
        XCTAssertNil(
            OnboardingAuthenticationValidation.message(
                authMode: .auto,
                password: "",
                selectedKeyIDs: ["key-1"]
            )
        )
    }

    @MainActor
    func testProbeAsksForThePassphraseOfTheServerKeyAndTheJumpHostKey() async throws {
        KeyUnlockCache.shared.clearAll()
        defer { KeyUnlockCache.shared.clearAll() }
        let context = try makeContext()
        for id in ["server-key", "jump-key"] {
            context.insert(KeyRecord(name: id, keyType: "ssh-ed25519", keychainID: id))
        }
        try context.save()
        var draft = makeDraft(jumpHost: OnboardingJumpHostDraft(
            name: "", hostname: "jump.example", port: 22, username: "jump", password: "",
            authMode: .key, preferredKeyIDs: ["jump-key"], preferredCertificateIDs: [], identitiesOnly: false
        ))
        draft.authMode = .key
        draft.preferredKeyIDs = ["server-key"]
        let key = Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)
        let prompts = PromptRecorder()
        let route = ProbeRouteRecorder()

        try? await OnboardingSSHProbe.run(
            draft: draft,
            modelContext: context,
            transport: makeTransport(recordingInto: route),
            secureStore: makeSecureStore(["server-key": key, "jump-key": key]),
            requestPassphrase: { prompt in
                prompts.keychainIDs.append(prompt.keychainID)
                return "fixture-pass"
            }
        )

        XCTAssertEqual(prompts.keychainIDs, ["server-key", "jump-key"])
        guard case .keys = await route.authentication else {
            return XCTFail("The server key was not offered")
        }
        guard case .keys = await route.hops.first?.authentication else {
            return XCTFail("The jump host key was not offered")
        }
    }

    func testProbeNamesTheReasonWhenAKeyStaysLocked() {
        let failure = KeyReadFailure(
            keychainID: "key", displayName: "Work", reason: "it is encrypted and no passphrase was entered"
        )
        let message = OnboardingSSHProbe.message(for: AuthResolutionError.keyUnreadable([failure]))
        XCTAssertTrue(message.contains("Work"), message)
        XCTAssertTrue(message.contains("no passphrase was entered"), message)
    }

    @MainActor
    func testCancelledProbeClosesItsPassphrasePrompt() async {
        let prompter = OnboardingPassphrasePrompter()
        let key = KeyPrompt(keychainID: "onboarding-\(UUID().uuidString)", displayName: "Work")
        let test = Task { await prompter.passphrase(for: key) }
        for _ in 0..<1_000 where prompter.request == nil {
            await Task.yield()
        }
        XCTAssertNotNil(prompter.request)
        prompter.entry = "typed"

        test.cancel()
        let answer = await test.value

        XCTAssertNil(answer)
        XCTAssertNil(prompter.request)
        XCTAssertEqual(prompter.entry, "")
    }

    /// The saved server uses its own jump host and not the one of the SSH config.
    @MainActor
    func testProbeTakesTheJumpHostOfTheFormInsteadOfTheConfigRoute() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try """
        Host server.example
          ProxyJump other
        Host other
          HostName other.example
          User ops
        """.write(to: config, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: config)
            ConfigStore.clearBookmark()
        }
        try ConfigStore.saveBookmark(for: config)
        let context = try makeContext()
        let route = ProbeRouteRecorder()

        try? await OnboardingSSHProbe.run(
            draft: makeDraft(jumpHost: OnboardingJumpHostDraft(
                name: "Jump", hostname: "jump.example", port: 2222, username: "jump", password: "jump-secret",
                authMode: .password, preferredKeyIDs: [], preferredCertificateIDs: [], identitiesOnly: false
            )),
            modelContext: context,
            transport: makeTransport(recordingInto: route),
            secureStore: makeSecureStore([:])
        )

        let hops = await route.hops
        XCTAssertEqual(hops.map(\.host.hostname), ["jump.example"])
        XCTAssertEqual(hops.map(\.host.port), [2222])
        guard case .password("jump-secret") = hops.first?.authentication,
              case .password("secret") = await route.authentication else {
            return XCTFail("Each host must get its own password")
        }
        XCTAssertEqual(
            try ModelContext(context.container).fetchCount(FetchDescriptor<ServerProfile>()), 0,
            "The test must not save the jump host"
        )
    }

    func testLeavingAsksOnlyWhenSomethingWasEntered() {
        var form = ServerProfileDraftBuilder(
            name: "", hostname: " ", port: "22", username: "", password: "", authMode: .password,
            selectedKeyIDs: [], selectedCertificateIDs: [], identitiesOnly: false, portForwards: [],
            jumpHost: .direct, usePersistentTmux: true
        )
        XCTAssertFalse(form.hasEnteredDetails)

        form.hostname = "server.example"
        XCTAssertTrue(form.hasEnteredDetails)

        form.hostname = ""
        var jump = ServerProfileDraftBuilder.JumpHostFields(
            name: "", hostname: "", port: "22", username: "", password: "", authMode: .password,
            selectedKeyIDs: [], selectedCertificateIDs: [], identitiesOnly: false
        )
        form.jumpHost = .custom(jump)
        XCTAssertFalse(form.hasEnteredDetails)
        jump.hostname = "jump.example"
        form.jumpHost = .custom(jump)
        XCTAssertTrue(form.hasEnteredDetails)
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        ))
    }

    private func makeDraft(jumpHost: OnboardingJumpHostDraft) -> OnboardingServerDraft {
        OnboardingServerDraft(
            name: "Probe Test",
            hostname: "server.example",
            port: 22,
            username: "termex",
            password: "secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil,
            customJumpHost: jumpHost
        )
    }

    private func makeTransport(recordingInto recorder: ProbeRouteRecorder) -> SSHTransportAdapter {
        SSHTransportAdapter(
            openShell: { _, authentication, hops, _, _, _, _, _, _, _, _ in
                await recorder.record(authentication, hops: hops)
                throw CancellationError()
            },
            disconnect: { _ in },
            startForward: { _, _, _, _, _, _, _ in throw CancellationError() },
            stopForward: { _, _ in },
            checkForward: { _, _ in false },
            setNetworkPolicy: { _ in }
        )
    }

    private func makeSecureStore(_ secrets: [String: Data]) -> SecureStoreAdapter {
        SecureStoreAdapter(
            read: { secrets[$0] },
            presenceStatus: { secrets[$0] == nil ? .missing : .present },
            save: { _, _ in }, saveSensitive: { _, _ in }, delete: { _ in }
        )
    }
}
