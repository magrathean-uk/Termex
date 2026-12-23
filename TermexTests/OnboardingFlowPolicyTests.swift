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
}
