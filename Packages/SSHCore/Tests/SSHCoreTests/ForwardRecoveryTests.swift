import XCTest
import SSHCore

final class ForwardRecoveryTests: XCTestCase {
    func testRecoveryDecisionForEachForward() {
        let cases: [(String, SSHForward, ForwardRecoveryAction, String)] = [
            ("local", SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 5555, targetHost: "127.0.0.1", targetPort: 22),
             .restore, "Forward can be restored."),
            ("missing target", SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 5555, targetHost: nil, targetPort: 22),
             .skip(.missingTargetHost), "Forward target host is required for local and remote forwards."),
            ("ephemeral remote", SSHForward(kind: .remote, bindAddress: "0.0.0.0", bindPort: 0, targetHost: "127.0.0.1", targetPort: 8080),
             .skip(.ephemeralBindPort), "Bind port 0 cannot be restored reliably after reconnect."),
            ("dynamic", SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080, targetHost: nil, targetPort: nil),
             .restore, "Dynamic forward can be restored."),
            ("invalid bind port", SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: -1, targetHost: nil, targetPort: nil),
             .skip(.invalidBindPort), "Bind port must be between 1 and 65535."),
            ("invalid target port", SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 5555, targetHost: "127.0.0.1", targetPort: 0),
             .skip(.invalidTargetPort), "Target port must be between 1 and 65535."),
        ]
        for (name, forward, action, message) in cases {
            let decision = ForwardRecoveryPlanner.decision(for: forward)
            XCTAssertEqual(decision.action, action, name)
            XCTAssertEqual(decision.message, message, name)
        }
    }

    func testForwardOpenToOtherDevicesIsRestoredOnlyWithConfirmation() {
        let local = SSHForward(kind: .local, bindAddress: "0.0.0.0", bindPort: 8080, targetHost: "db", targetPort: 5432)
        let dynamic = SSHForward(kind: .dynamic, bindAddress: "::", bindPort: 1080)
        for forward in [local, dynamic] {
            XCTAssertEqual(ForwardRecoveryPlanner.decision(for: forward).action, .skip(.needsOtherDevicesConfirmation))
            XCTAssertEqual(ForwardRecoveryPlanner.decision(for: forward, otherDevicesConfirmed: true).action, .restore)
        }

        // The address of a remote forward is on the server.
        let remote = SSHForward(kind: .remote, bindAddress: "0.0.0.0", bindPort: 9000, targetHost: "localhost", targetPort: 3000)
        XCTAssertEqual(ForwardRecoveryPlanner.decision(for: remote).action, .restore)
    }

    func testOnlyLoopbackAddressesStayOnThisDevice() {
        for address in ["127.0.0.1", " 127.0.0.1 ", "127.8.9.10", "::1", "[::1]", "0:0:0:0:0:0:0:1", "::ffff:127.0.0.1", "localhost", "LocalHost"] {
            XCTAssertTrue(ForwardBindAddress.isLoopback(address), address)
        }
        for address in ["", "*", "0", "0.0.0.0", "::", "[::]", "192.0.2.10", "2001:db8::1", "::ffff:192.0.2.10", "example.com", "localhost.example.com", "127.0.0.1.example.com"] {
            XCTAssertFalse(ForwardBindAddress.isLoopback(address), address)
        }
    }
}
