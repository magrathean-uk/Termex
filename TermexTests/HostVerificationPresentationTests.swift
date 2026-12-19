import XCTest
@testable import Termex

@MainActor
final class HostVerificationPresentationTests: XCTestCase {
    override func setUp() async throws {
        KnownHostsPromptCoordinator.shared.resetForTesting()
    }

    override func tearDown() async throws {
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

    func testRequestRemembersRequestingScene() async {
        let coordinator = KnownHostsPromptCoordinator.shared
        let trust = KnownHostTrustRequest(hostname: "h.example", port: 22, fingerprint: "SHA256:x", keyType: "ssh-ed25519")
        let task = Task { await coordinator.requestDecision(for: trust, sceneID: "scene-2") }
        while coordinator.pendingRequest == nil { await Task.yield() }
        XCTAssertEqual(coordinator.pendingRequest?.sceneID, "scene-2")
        coordinator.respond(to: coordinator.pendingRequest!, approved: false)
        let result = await task.value
        XCTAssertFalse(result)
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
