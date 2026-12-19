import Foundation
import SSHCore
import TerminalKit
import XCTest
@testable import Termex

@MainActor
final class ForwardPresentationTests: XCTestCase {
    private func session(
        _ forward: SSHForward,
        status: ForwardSession.Status = .active,
        error: String? = nil
    ) -> ForwardSession {
        ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: forward,
            source: .manual,
            status: status,
            lastError: error
        )
    }

    private let local = SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetHost: "db", targetPort: 5432)

    func testOnlyConfirmedListenersAreCounted() {
        let sessions = [
            session(local),
            session(local, status: .inactive, error: "connection closed"),
            session(local, status: .error, error: "bind failed"),
        ]
        XCTAssertEqual(ForwardSession.confirmedListenerCount(in: sessions), 1)
        XCTAssertEqual(sessions.count, 3, "stopped and failed entries stay listed")
        XCTAssertEqual(sessions[1].lastError, "connection closed")
    }

    func testStoppedForwardLeavesCountImmediately() {
        var sessions = [session(local), session(local)]
        XCTAssertEqual(ForwardSession.confirmedListenerCount(in: sessions), 2)
        sessions[0].status = .inactive
        XCTAssertEqual(ForwardSession.confirmedListenerCount(in: sessions), 1)
    }

    func testDirectionAndEndpointsForEachKind() {
        let remote = session(SSHForward(kind: .remote, bindAddress: "0.0.0.0", bindPort: 9000, targetHost: "localhost", targetPort: 3000))
        let dynamic = session(SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080))
        let localSession = session(local)

        XCTAssertEqual(localSession.directionTitle, "Local")
        XCTAssertEqual(localSession.listeningDescription, "This device 127.0.0.1:8080")
        XCTAssertEqual(localSession.destinationDescription, "db:5432 (server side)")
        XCTAssertEqual(remote.directionTitle, "Remote")
        XCTAssertEqual(remote.listeningDescription, "Server 0.0.0.0:9000")
        XCTAssertEqual(remote.destinationDescription, "localhost:3000 (this device)")
        XCTAssertEqual(dynamic.directionTitle, "Dynamic")
        XCTAssertEqual(dynamic.destinationDescription, "SOCKS proxy")
    }

    func testPreviewOriginAllowsOnlyTunnelOriginCaseInsensitively() throws {
        let origin = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/"))
        typealias C = WebTunnelPreviewModel
        XCTAssertTrue(C.isAllowedNavigation(try XCTUnwrap(URL(string: "http://127.0.0.1:8080/a?b=1")), origin: origin))
        XCTAssertFalse(C.isAllowedNavigation(try XCTUnwrap(URL(string: "http://127.0.0.1:9090/")), origin: origin))
        XCTAssertFalse(C.isAllowedNavigation(try XCTUnwrap(URL(string: "https://127.0.0.1:8080/")), origin: origin))
        XCTAssertFalse(C.isAllowedNavigation(try XCTUnwrap(URL(string: "http://example.com:8080/")), origin: origin))
    }

    func testPreviewModelRetryReturnsToLoadingAndBumpsToken() {
        let model = WebTunnelPreviewModel()
        model.phase = .failed("offline")
        let token = model.retryToken
        model.retry()
        XCTAssertEqual(model.phase, .loading)
        XCTAssertEqual(model.retryToken, token + 1)
    }

    func testCancelledLoadsAreNotFailures() {
        XCTAssertTrue(WebTunnelPreviewModel.isIgnorable(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertFalse(WebTunnelPreviewModel.isIgnorable(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)))
    }
}
