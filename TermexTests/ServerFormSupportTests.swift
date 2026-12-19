import XCTest
@testable import Termex

final class ServerFormSupportTests: XCTestCase {
    private func draft(
        host: String = "example.test",
        port: Int = 22,
        user: String = "alice",
        keys: [String] = [],
        jumpHostID: UUID? = nil
    ) -> OnboardingServerDraft {
        OnboardingServerDraft(
            name: "Test",
            hostname: host,
            port: port,
            username: user,
            password: "pw",
            authMode: .password,
            preferredKeyIDs: keys,
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: jumpHostID
        )
    }

    private func fingerprint(_ draft: OnboardingServerDraft) -> OnboardingProbeFingerprint {
        OnboardingProbeFingerprint(draft)
    }

    // MARK: Probe tracking

    func testEarlierSuccessDoesNotDescribeEditedDraft() {
        var tracker = OnboardingProbeTracker()
        let original = fingerprint(draft())
        let token = tracker.begin(for: original)
        tracker.complete(generation: token, status: .success("Connected"))
        XCTAssertEqual(tracker.visibleStatus(for: original), .success("Connected"))

        for edited in [
            draft(host: "other.test"),
            draft(port: 2222),
            draft(user: "bob"),
            draft(keys: ["k1"]),
            draft(jumpHostID: UUID()),
        ] {
            XCTAssertEqual(tracker.visibleStatus(for: fingerprint(edited)), .idle)
        }
    }

    func testChangingDraftWhileTestingIgnoresLateCompletion() {
        var tracker = OnboardingProbeTracker()
        let token = tracker.begin(for: fingerprint(draft()))
        XCTAssertTrue(tracker.visibleStatus(for: fingerprint(draft())).isTesting)

        let edited = fingerprint(draft(host: "other.test"))
        tracker.draftChanged(to: edited)
        XCTAssertFalse(tracker.complete(generation: token, status: .success("late")))
        XCTAssertEqual(tracker.visibleStatus(for: edited), .idle)
        // Even after reverting the edit, the superseded result must not appear.
        XCTAssertEqual(tracker.visibleStatus(for: fingerprint(draft())), .idle)
    }

    func testNewerRunSupersedesOlderCompletion() {
        var tracker = OnboardingProbeTracker()
        let current = fingerprint(draft())
        let first = tracker.begin(for: current)
        let second = tracker.begin(for: current)
        XCTAssertFalse(tracker.complete(generation: first, status: .failure("old")))
        XCTAssertTrue(tracker.complete(generation: second, status: .success("new")))
        XCTAssertEqual(tracker.visibleStatus(for: current), .success("new"))
    }

    func testUnrelatedEditKeepsResult() {
        var tracker = OnboardingProbeTracker()
        let current = fingerprint(draft())
        let token = tracker.begin(for: current)
        tracker.complete(generation: token, status: .success("ok"))
        var renamed = draft()
        renamed.name = "Renamed"
        tracker.draftChanged(to: fingerprint(renamed))
        XCTAssertEqual(tracker.visibleStatus(for: fingerprint(renamed)), .success("ok"))
    }

    func testKeyOrderDoesNotChangeFingerprint() {
        XCTAssertEqual(fingerprint(draft(keys: ["a", "b"])), fingerprint(draft(keys: ["b", "a"])))
    }

    // MARK: Ports

    func testPortInputIsPlainDigits() {
        XCTAssertEqual(ServerPortInput.digitsOnly("2,222"), "2222")
        XCTAssertEqual(ServerPortInput.digitsOnly("٢٢"), "")
        XCTAssertEqual(ServerPortInput.parse("2222"), 2222)
        XCTAssertNil(ServerPortInput.parse("2,222"))
        XCTAssertNil(ServerPortInput.parse("+22"))
        XCTAssertNil(ServerPortInput.parse("0"))
        XCTAssertNil(ServerPortInput.parse("65536"))
        XCTAssertNil(ServerPortInput.parse(""))
    }

    func testEssentialsValidation() {
        XCTAssertNil(ServerEssentialsValidation.message(hostname: "h", username: "u", port: "22"))
        XCTAssertNotNil(ServerEssentialsValidation.message(hostname: " ", username: "u", port: "22"))
        XCTAssertNotNil(ServerEssentialsValidation.message(hostname: "h", username: "u", port: "x"))
    }

    // MARK: Transport

    func testLocalProfileHidesSSHOnlyControls() {
        let local = ServerTransportCapabilities(.local)
        XCTAssertFalse(local.showsAuthentication)
        XCTAssertFalse(local.showsJumpHost)
        XCTAssertFalse(local.showsAgentForwarding)
        XCTAssertFalse(local.showsPersistentTmux)
        XCTAssertFalse(local.showsRemoteEndpoint)
        let ssh = ServerTransportCapabilities(.ssh)
        XCTAssertTrue(ssh.showsAuthentication && ssh.showsJumpHost && ssh.showsAgentForwarding && ssh.showsPersistentTmux)
    }

    func testLocalDraftKeepsTransportWithoutHostOrUser() {
        let builder = ServerProfileDraftBuilder(
            name: "Here",
            hostname: "",
            port: "22",
            username: "",
            password: "",
            authMode: .password,
            selectedKeyIDs: [],
            selectedCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHost: .direct,
            connectionTransport: .local,
            closeOnDisconnectOverride: true
        )
        let draft = builder.makeDraft()
        XCTAssertEqual(draft?.connectionTransport, .local)
        XCTAssertEqual(draft?.closeOnDisconnectOverride, true)

        var ssh = builder
        ssh.connectionTransport = .ssh
        XCTAssertNil(ssh.makeDraft())
    }

    func testFormAndFooterShareOneColumn() {
        XCTAssertEqual(OnboardingLayoutMetrics.maxContentWidth, TermexDesign.contentMaxWidth)
    }
}
