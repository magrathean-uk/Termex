import XCTest
import SSHCore

final class ForwardRecoveryTests: XCTestCase {
    func testLocalForwardWithFixedBindPortAndTargetIsRestorable() {
        let decision = ForwardRecoveryPlanner.decision(
            for: SSHForward(
                kind: .local,
                bindAddress: "127.0.0.1",
                bindPort: 5555,
                targetHost: "127.0.0.1",
                targetPort: 22
            )
        )

        XCTAssertEqual(decision.action, .restore)
        XCTAssertEqual(decision.message, "Forward can be restored.")
    }

    func testLocalForwardWithoutTargetIsSkipped() {
        let decision = ForwardRecoveryPlanner.decision(
            for: SSHForward(
                kind: .local,
                bindAddress: "127.0.0.1",
                bindPort: 5555,
                targetHost: nil,
                targetPort: 22
            )
        )

        XCTAssertEqual(decision.action, .skip(.missingTargetHost))
        XCTAssertEqual(decision.message, "Forward target host is required for local and remote forwards.")
    }

    func testRemoteForwardWithEphemeralBindPortIsSkipped() {
        let decision = ForwardRecoveryPlanner.decision(
            for: SSHForward(
                kind: .remote,
                bindAddress: "0.0.0.0",
                bindPort: 0,
                targetHost: "127.0.0.1",
                targetPort: 8080
            )
        )

        XCTAssertEqual(decision.action, .skip(.ephemeralBindPort))
        XCTAssertEqual(decision.message, "Bind port 0 cannot be restored reliably after reconnect.")
    }

    func testDynamicForwardIgnoresTargetAndCanBeRestored() {
        let decision = ForwardRecoveryPlanner.decision(
            for: SSHForward(
                kind: .dynamic,
                bindAddress: "127.0.0.1",
                bindPort: 1080,
                targetHost: nil,
                targetPort: nil
            )
        )

        XCTAssertEqual(decision.action, .restore)
        XCTAssertEqual(decision.message, "Dynamic forward can be restored.")
    }

    func testDynamicForwardWithInvalidBindPortIsSkipped() {
        let decision = ForwardRecoveryPlanner.decision(
            for: SSHForward(
                kind: .dynamic,
                bindAddress: "127.0.0.1",
                bindPort: -1,
                targetHost: nil,
                targetPort: nil
            )
        )

        XCTAssertEqual(decision.action, .skip(.invalidBindPort))
        XCTAssertEqual(decision.message, "Bind port must be between 1 and 65535.")
    }

    func testLocalForwardWithInvalidTargetPortIsSkipped() {
        let decision = ForwardRecoveryPlanner.decision(
            for: SSHForward(
                kind: .local,
                bindAddress: "127.0.0.1",
                bindPort: 5555,
                targetHost: "127.0.0.1",
                targetPort: 0
            )
        )

        XCTAssertEqual(decision.action, .skip(.invalidTargetPort))
        XCTAssertEqual(decision.message, "Target port must be between 1 and 65535.")
    }
}
