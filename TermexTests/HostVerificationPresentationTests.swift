import XCTest
@testable import Termex

@MainActor
final class HostVerificationPresentationTests: XCTestCase {
    override func setUp() async throws {
        KnownHostsPromptCoordinator.shared.resetForTesting()
    }

    override func tearDown() async throws {
        KnownHostsPromptCoordinator.shared.unregisterScene("window-1")
        KnownHostsPromptCoordinator.shared.unregisterScene("window-2")
        KnownHostsPromptCoordinator.shared.resetForTesting()
    }

    func testOwningSceneIsRequesterWhileItExists() {
        XCTAssertEqual(
            KnownHostsPromptCoordinator.owningScene(requested: "b", foreground: "a", registered: ["a", "b"]),
            "b"
        )
    }

    func testOwningSceneFallsBackToForegroundThenAnyScene() {
        XCTAssertEqual(
            KnownHostsPromptCoordinator.owningScene(requested: "gone", foreground: "a", registered: ["a", "b"]),
            "a"
        )
        XCTAssertEqual(
            KnownHostsPromptCoordinator.owningScene(requested: "gone", foreground: nil, registered: ["z", "b"]),
            "b"
        )
        XCTAssertNil(KnownHostsPromptCoordinator.owningScene(requested: "a", foreground: "a", registered: []))
    }

    func testRequestRemembersRequestingScene() async throws {
        let coordinator = KnownHostsPromptCoordinator.shared
        let trust = KnownHostTrustRequest(hostname: "h.example", port: 22, fingerprint: "SHA256:x", keyType: "ssh-ed25519")
        let task = PromptCaller { await coordinator.requestDecision(for: trust, sceneID: "scene-2") }
        defer { task.cancel() }
        try await coordinator.waitForCallers(1)
        let pending = try XCTUnwrap(coordinator.pendingRequest)
        XCTAssertEqual(pending.sceneID, "scene-2")
        coordinator.respond(to: pending, approved: false)
        let result = try await task.value()
        XCTAssertFalse(result)
    }

    func testPromptOfOneWindowDoesNotHoldUpAnotherWindow() async throws {
        let coordinator = KnownHostsPromptCoordinator.shared
        coordinator.registerScene("window-1")
        coordinator.registerScene("window-2")
        let first = PromptCaller { await coordinator.requestDecision(for: self.request("a.example.com"), sceneID: "window-1") }
        defer { first.cancel() }
        try await coordinator.waitForCallers(1)
        XCTAssertEqual(coordinator.requests.count, 1)
        let second = PromptCaller { await coordinator.requestDecision(for: self.request("b.example.com"), sceneID: "window-2") }
        defer { second.cancel() }
        try await coordinator.waitForCallers(2)
        XCTAssertEqual(coordinator.requests.count, 2)

        XCTAssertEqual(coordinator.requestToShow(in: "window-1")?.hostname, "a.example.com")
        let shown = try XCTUnwrap(coordinator.requestToShow(in: "window-2"))
        XCTAssertEqual(shown.hostname, "b.example.com")
        XCTAssertEqual(coordinator.queuedRequestCount, 0)

        coordinator.respond(to: shown, approved: true)
        let secondAnswer = try await second.value()
        XCTAssertTrue(secondAnswer)
        let waiting = try XCTUnwrap(coordinator.requestToShow(in: "window-1"), "the first window still asks")
        coordinator.respond(to: waiting, approved: false)
        let firstAnswer = try await first.value()
        XCTAssertFalse(firstAnswer)
    }

    func testTrustAnswersTheSameQuestionInAnotherWindowAndCancelDoesNot() async throws {
        let coordinator = KnownHostsPromptCoordinator.shared
        coordinator.registerScene("window-1")
        coordinator.registerScene("window-2")
        for approved in [true, false] {
            let first = PromptCaller { await coordinator.requestDecision(for: self.request("a.example.com"), sceneID: "window-1") }
            defer { first.cancel() }
            try await coordinator.waitForCallers(1)
            XCTAssertEqual(coordinator.requests.count, 1)
            let second = PromptCaller { await coordinator.requestDecision(for: self.request("A.Example.com"), sceneID: "window-2") }
            defer { second.cancel() }
            try await coordinator.waitForCallers(2)
            XCTAssertEqual(coordinator.requests.count, 2)

            coordinator.respond(to: try XCTUnwrap(coordinator.requestToShow(in: "window-1")), approved: approved)
            let firstAnswer = try await first.value()
            XCTAssertEqual(firstAnswer, approved)
            XCTAssertEqual(coordinator.requests.count, approved ? 0 : 1)
            if let other = coordinator.requestToShow(in: "window-2") {
                coordinator.respond(to: other, approved: true)
            }
            let secondAnswer = try await second.value()
            XCTAssertTrue(secondAnswer)
        }
    }

    func testTwoSpellingsOfAHostShareOnePrompt() async throws {
        let coordinator = KnownHostsPromptCoordinator.shared
        let first = PromptCaller { await coordinator.requestDecision(for: self.request("Example.com"), sceneID: "window-1") }
        defer { first.cancel() }
        try await coordinator.waitForCallers(1)
        XCTAssertEqual(coordinator.requests.count, 1)
        let second = PromptCaller { await coordinator.requestDecision(for: self.request("example.com"), sceneID: "window-1") }
        defer { second.cancel() }
        try await coordinator.waitForCallers(2)

        XCTAssertEqual(coordinator.requests.count, 1)
        coordinator.respond(to: try XCTUnwrap(coordinator.pendingRequest), approved: true)
        let answers = [try await first.value(), try await second.value()]
        XCTAssertEqual(answers, [true, true])
    }

    func testOnlyConnectionsToThePromptedHostWaitForTrust() {
        let snapshot = KnownHostTrustSnapshot(
            activePrompt: request("jump.example.com"),
            queuedRequestCount: 0,
            latestEvent: nil
        )
        let other = KnownHostEndpointKey(hostname: "other.example.com", port: 22)
        XCTAssertFalse(snapshot.isWaiting(for: [other]))
        XCTAssertTrue(snapshot.isWaiting(for: [other, KnownHostEndpointKey(hostname: "Jump.example.com", port: 22)]))
    }

    private func request(_ hostname: String) -> KnownHostTrustRequest {
        KnownHostTrustRequest(hostname: hostname, port: 22, fingerprint: "SHA256:x", keyType: "ssh-ed25519")
    }

    func testPassphraseStatusIsSpelledOutAndNeverGuessed() {
        typealias P = KeyIdentityPresentation
        XCTAssertEqual(P.passphraseStatus(encrypted: true, passphraseSaved: true, savedPassphraseMissing: false), "Passphrase saved")
        XCTAssertEqual(P.passphraseStatus(encrypted: true, passphraseSaved: false, savedPassphraseMissing: false), "Passphrase not saved")
        XCTAssertEqual(P.passphraseStatus(encrypted: true, passphraseSaved: true, savedPassphraseMissing: true), "Passphrase not saved")
        XCTAssertEqual(P.passphraseStatus(encrypted: false, passphraseSaved: false, savedPassphraseMissing: false), "No passphrase")
        XCTAssertEqual(P.passphraseStatus(encrypted: nil, passphraseSaved: false, savedPassphraseMissing: false), "Passphrase status unknown")
    }

    func testCertificateSummaryAndFingerprintForms() {
        typealias P = KeyIdentityPresentation
        XCTAssertNil(P.certificateSummary(count: 0))
        XCTAssertEqual(P.certificateSummary(count: 1), "1 certificate attached")
        XCTAssertEqual(P.certificateSummary(count: 3), "3 certificates attached")
        XCTAssertEqual(P.fullFingerprint("abc"), "SHA256:abc")
        XCTAssertEqual(P.fullFingerprint("SHA256:abc"), "SHA256:abc")
        XCTAssertNil(P.fullFingerprint(nil))
        XCTAssertNil(P.fullFingerprint(""))
        let long = "SHA256:" + String(repeating: "A", count: 43)
        XCTAssertLessThan(P.abbreviated(long).count, long.count)
        XCTAssertTrue(P.abbreviated(long).hasSuffix("AAAAAA"))
        XCTAssertEqual(P.abbreviated("SHA256:short"), "SHA256:short")
    }

    func testChangedKeyDiagnosticCarriesBothIdentitiesInFull() {
        let error = KnownHostsError.keyMismatch(hostname: "h.example", port: 2222, expected: "SHA256:old", received: "SHA256:new")
        let diagnostic = SSHDiagnostic.from(error)
        XCTAssertEqual(
            diagnostic.keyChange,
            SSHDiagnostic.KeyChange(hostname: "h.example", port: 2222, expected: "SHA256:old", received: "SHA256:new")
        )
    }
}
