import SSHCore
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class ServerConnectionTestTests: XCTestCase {
    private actor LoginRecorder {
        private(set) var logins: [(host: SSHHost, authentication: SSHAuthentication, hops: [SSHProxyHop])] = []

        func record(_ host: SSHHost, _ authentication: SSHAuthentication, _ hops: [SSHProxyHop]) {
            logins.append((host, authentication, hops))
        }
    }

    private actor PromptRecorder {
        private(set) var keychainIDs: [String] = []

        func record(_ keychainID: String) {
            keychainIDs.append(keychainID)
        }
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self,
        ])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
    }

    private func draft(password: String, jump: OnboardingJumpHostDraft? = nil) -> OnboardingServerDraft {
        OnboardingServerDraft(
            name: "Prod",
            hostname: "prod.example.com",
            port: 2200,
            username: "deploy",
            password: password,
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil,
            customJumpHost: jump
        )
    }

    private func password(_ authentication: SSHAuthentication?) -> String? {
        guard case let .password(password) = authentication else { return nil }
        return password
    }

    func testTypedLoginsAreTriedAsTypedAndNothingIsSaved() async throws {
        let container = try makeContainer()
        let recorder = LoginRecorder()
        let jump = OnboardingJumpHostDraft(
            name: "",
            hostname: "jump.example.com",
            port: 22,
            username: "ops",
            password: "jump-secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false
        )

        let host = try await ServerConnectionTest.run(
            draft: draft(password: "typed ", jump: jump),
            savedPasswordID: "saved",
            container: container,
            secureStore: storeWithSavedPassword,
            configStorage: makeSSHConfigFixture().storage,
            login: { host, authentication, hops, _, _, _ in await recorder.record(host, authentication, hops) },
            requestPassphrase: { _ in nil }
        )

        let logins = await recorder.logins
        let login = try XCTUnwrap(logins.first)
        XCTAssertEqual(host.hostname, "prod.example.com")
        XCTAssertEqual(login.host.port, 2200)
        XCTAssertEqual(password(login.authentication), "typed ")
        XCTAssertEqual(login.hops.map(\.host.hostname), ["jump.example.com"])
        XCTAssertEqual(password(login.hops.first?.authentication), "jump-secret")
        XCTAssertTrue(try ModelContext(container).fetch(FetchDescriptor<ServerProfile>()).isEmpty)
    }

    func testSavedPasswordIsUsedWhileTheFieldIsEmpty() async throws {
        let recorder = LoginRecorder()
        _ = try await ServerConnectionTest.run(
            draft: draft(password: ""),
            savedPasswordID: "saved",
            container: try makeContainer(),
            secureStore: storeWithSavedPassword,
            configStorage: makeSSHConfigFixture().storage,
            login: { host, authentication, hops, _, _, _ in await recorder.record(host, authentication, hops) },
            requestPassphrase: { _ in nil }
        )
        let logins = await recorder.logins
        XCTAssertEqual(password(logins.first?.authentication), "saved-secret")
    }

    func testTypedPassphraseIsNotSharedBeforeItHasOpenedTheKey() async throws {
        let model = ServerConnectionTestModel()
        let key = KeyPrompt(keychainID: "test-key-\(UUID().uuidString)", displayName: "Key")
        let request = Task { await model.requestPassphrase(for: key) }
        for _ in 0..<200 where model.passphrasePrompt == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        model.answerPassphrase("mistyped")
        let answer = await request.value
        XCTAssertEqual(answer, "mistyped")
        XCTAssertNil(KeyUnlockCache.shared.passphrase(for: key.keychainID))
    }

    func testFailureNamesTheStep() async throws {
        do {
            _ = try await ServerConnectionTest.run(
                draft: draft(password: "typed"),
                container: try makeContainer(),
                secureStore: storeWithSavedPassword,
                configStorage: makeSSHConfigFixture().storage,
                login: { _, _, _, _, _, progress in
                    progress(.authenticating)
                    throw SSHCoreError.connectionLost
                },
                requestPassphrase: { _ in nil }
            )
            XCTFail("The test should fail.")
        } catch let failure as ServerConnectionTest.Failure {
            XCTAssertEqual(failure.step, .signIn)
        }

        let timeout = SSHCoreError.timeout
        XCTAssertEqual(ServerConnectionTest.failedStep(for: timeout, reached: .connectingTransport), .host)
        XCTAssertEqual(
            ServerConnectionTest.failedStep(
                for: KnownHostsError.trustDenied(hostname: "prod.example.com", port: 22), reached: .authenticating
            ),
            .hostKey
        )
        let changedKey = KnownHostsJumpRouteError(
            mismatch: .keyMismatch(hostname: "10.0.0.5", port: 22, expected: "SHA256:old", received: "SHA256:new"),
            jumpHosts: ["gateway"]
        )
        XCTAssertEqual(ServerConnectionTest.failedStep(for: changedKey, reached: .authenticating), .hostKey)
        XCTAssertEqual(ServerConnectionTest.failedStep(for: AuthResolutionError.missingPassword, reached: nil), .signIn)
        XCTAssertEqual(ServerConnectionTest.failedStep(for: AuthResolutionError.jumpHostNotFound("Prod"), reached: nil), .host)
    }

    func testPassphrasesOfTheServerKeyAndTheJumpHostKeyAreAskedFor() async throws {
        KeyUnlockCache.shared.clearAll()
        defer { KeyUnlockCache.shared.clearAll() }
        let container = try makeContainer()
        let context = ModelContext(container)
        for id in ["server-key", "jump-key"] {
            context.insert(KeyRecord(name: id, keyType: "ssh-ed25519", keychainID: id))
        }
        try context.save()
        var form = draft(password: "", jump: OnboardingJumpHostDraft(
            name: "", hostname: "jump.example.com", port: 22, username: "ops", password: "",
            authMode: .key, preferredKeyIDs: ["jump-key"], preferredCertificateIDs: [], identitiesOnly: false
        ))
        form.authMode = .key
        form.preferredKeyIDs = ["server-key"]
        let key = Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)
        let recorder = LoginRecorder()
        let prompts = PromptRecorder()

        _ = try await ServerConnectionTest.run(
            draft: form,
            container: container,
            secureStore: SecureStoreAdapter(
                read: { ["server-key", "jump-key"].contains($0) ? key : nil },
                presenceStatus: { ["server-key", "jump-key"].contains($0) ? .present : .missing },
                save: { _, _ in }, delete: { _ in }
            ),
            configStorage: makeSSHConfigFixture().storage,
            login: { host, authentication, hops, _, _, _ in await recorder.record(host, authentication, hops) },
            requestPassphrase: { prompt in
                await prompts.record(prompt.keychainID)
                return "fixture-pass"
            }
        )

        let asked = await prompts.keychainIDs
        XCTAssertEqual(asked, ["server-key", "jump-key"])
        let logins = await recorder.logins
        guard case .keys = logins.first?.authentication else {
            return XCTFail("The server key was not offered")
        }
        guard case .keys = logins.first?.hops.first?.authentication else {
            return XCTFail("The jump host key was not offered")
        }
    }

    /// The saved server uses its own jump host and not the one of the SSH config.
    func testJumpHostOfTheFormReplacesTheRouteOfTheConfig() async throws {
        let sshConfig = try makeSSHConfigFixture()
        try sshConfig.importConfig("""
        Host prod.example.com
          ProxyJump other
        Host other
          HostName other.example.com
          User ops
        """)
        let recorder = LoginRecorder()

        _ = try await ServerConnectionTest.run(
            draft: draft(password: "typed", jump: OnboardingJumpHostDraft(
                name: "Jump", hostname: "jump.example.com", port: 2222, username: "ops", password: "jump-secret",
                authMode: .password, preferredKeyIDs: [], preferredCertificateIDs: [], identitiesOnly: false
            )),
            container: try makeContainer(),
            secureStore: storeWithSavedPassword,
            configStorage: sshConfig.storage,
            login: { host, authentication, hops, _, _, _ in await recorder.record(host, authentication, hops) },
            requestPassphrase: { _ in nil }
        )

        let logins = await recorder.logins
        XCTAssertEqual(logins.first?.hops.map(\.host.hostname), ["jump.example.com"])
        XCTAssertEqual(logins.first?.hops.map(\.host.port), [2222])
    }

    func testKeyThatStaysLockedIsNamedWithTheReason() {
        let locked = AuthResolutionError.keyUnreadable([
            KeyReadFailure(keychainID: "key", displayName: "Work", reason: "it is encrypted and no passphrase was entered")
        ])
        let ofJumpHost = JumpHostCredentialsError(
            name: "Bastion", host: SSHHost(hostname: "jump.example.com", port: 22, username: "ops"), reason: locked
        )
        for error in [locked, ofJumpHost] as [any Error] {
            let step = ServerConnectionTest.failedStep(for: error, reached: nil)
            XCTAssertEqual(step, .signIn)
            let message = ServerConnectionTest.Failure(step: step, underlying: error).localizedDescription
            XCTAssertTrue(message.contains("Work"), message)
            XCTAssertTrue(message.contains("no passphrase was entered"), message)
        }
    }

    /// Importing another SSH config changes none of the details.
    func testACancelledTestShowsNoResultForTheSameDetails() {
        var tracker = OnboardingProbeTracker()
        let details = OnboardingProbeFingerprint(draft(password: "typed"))
        let token = tracker.begin(for: details)
        tracker.complete(generation: token, status: .success("Connected"))
        XCTAssertEqual(tracker.visibleStatus(for: details), .success("Connected"))
        XCTAssertFalse(tracker.isTesting, "Back keeps a finished result")
        tracker.invalidate()
        XCTAssertEqual(tracker.visibleStatus(for: details), .idle)

        let late = tracker.begin(for: details)
        XCTAssertTrue(tracker.isTesting, "Back ends a running test")
        tracker.invalidate()
        XCTAssertFalse(tracker.complete(generation: late, status: .success("Late")))
        XCTAssertEqual(tracker.visibleStatus(for: details), .idle)
    }

    func testCancelledTestClosesItsPassphrasePrompt() async {
        let model = ServerConnectionTestModel()
        let key = KeyPrompt(keychainID: "connection-test-\(UUID().uuidString)", displayName: "Work")
        let request = Task { await model.requestPassphrase(for: key) }
        for _ in 0..<1_000 where model.passphrasePrompt == nil {
            await Task.yield()
        }
        XCTAssertNotNil(model.passphrasePrompt)

        request.cancel()
        let answer = await request.value

        XCTAssertNil(answer)
        XCTAssertNil(model.passphrasePrompt)
    }

    private var storeWithSavedPassword: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { $0 == "saved" ? Data("saved-secret".utf8) : nil },
            presenceStatus: { $0 == "saved" ? .present : .missing },
            save: { _, _ in },
            delete: { _ in }
        )
    }
}
