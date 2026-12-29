import Foundation
import SSHCore
import SwiftData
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
        XCTAssertEqual(dynamic.destinationDescription, "SOCKS5 proxy")
    }

    func testPreviewOriginAllowsOnlyTunnelOriginCaseInsensitively() throws {
        let origin = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/"))
        typealias C = WebTunnelPreviewModel
        XCTAssertTrue(C.isAllowedNavigation(try XCTUnwrap(URL(string: "http://127.0.0.1:8080/a?b=1")), origin: origin))
        XCTAssertFalse(C.isAllowedNavigation(try XCTUnwrap(URL(string: "http://127.0.0.1:9090/")), origin: origin))
        XCTAssertFalse(C.isAllowedNavigation(try XCTUnwrap(URL(string: "https://127.0.0.1:8080/")), origin: origin))
        XCTAssertFalse(C.isAllowedNavigation(try XCTUnwrap(URL(string: "http://example.com:8080/")), origin: origin))
        // WebKit drops the default port from the address that it asks about.
        XCTAssertTrue(C.isAllowedNavigation(
            try XCTUnwrap(URL(string: "http://127.0.0.1/")),
            origin: try XCTUnwrap(URL(string: "http://127.0.0.1:80/"))
        ))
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

    // MARK: Web preview

    private let interrupted = NSError(domain: "WebKitErrorDomain", code: 102)

    func testFirstPageThatRedirectsOutsideTheTunnelSaysWhereItLeads() throws {
        let model = WebTunnelPreviewModel()
        model.loadStarted()
        model.loadBlocked(try XCTUnwrap(URL(string: "https://example.com:8443/login?token=abc")))
        model.loadFailed(interrupted)
        guard case let .failed(message) = model.phase else {
            return XCTFail("The preview still looks as if it were loading.")
        }
        XCTAssertTrue(message.contains("https://example.com:8443"), message)
        XCTAssertFalse(message.contains("token"), message)
    }

    func testBlockedRedirectAfterAPageWasShownReturnsToThatPage() throws {
        let model = WebTunnelPreviewModel()
        model.loadStarted()
        model.pageShown()
        model.loadFinished()

        model.loadStarted()
        model.loadBlocked(try XCTUnwrap(URL(string: "https://example.com/")))
        model.loadFailed(interrupted)
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.blockedAddress, "https://example.com")

        model.loadStarted()
        XCTAssertNil(model.blockedAddress)
    }

    func testLoadThatEndsWithoutAPageFailsAndASupersededOneDoesNot() {
        let model = WebTunnelPreviewModel()
        model.loadStarted()
        model.loadFailed(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        XCTAssertEqual(model.phase, .loading)
        model.loadFailed(interrupted)
        XCTAssertNotEqual(model.phase, .loading)
    }

    /// A start that stays under way until the test ends it.
    private struct SuspendedStart {
        let task: Task<ForwardSession?, Never>
        private let result: AsyncStream<ForwardSession?>.Continuation

        init() {
            let (stream, continuation) = AsyncStream.makeStream(of: ForwardSession?.self)
            result = continuation
            task = Task {
                for await session in stream { return session }
                return nil
            }
        }

        func end(with session: ForwardSession?) {
            result.yield(session)
            result.finish()
        }
    }

    private func previewSession(port: Int) -> ForwardSession {
        session(SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: port, targetHost: "web", targetPort: 80))
    }

    func testNoPreviewOpensAfterForwardsClosedInEitherOrder() async {
        for order in [[0, 1], [1, 0]] {
            let starts = [SuspendedStart(), SuspendedStart()]
            let previews = ForwardPreviewWaits()
            var ended: [Int] = []
            var opened: [Int?] = []
            let waits = starts.indices.map { index in
                previews.add(starts[index].task, wanted: true, onEnd: { ended.append(index) }, open: { opened.append($0.port) })
            }

            previews.cancelAll()
            // The sheet is open again, with waits of its own, when the old starts end.
            let reopened = ForwardPreviewWaits()
            let newStart = SuspendedStart()
            let newWait = reopened.add(newStart.task, wanted: true, onEnd: {}, open: { opened.append($0.port) })
            for index in order {
                XCTAssertFalse(starts[index].task.isCancelled, "closing the sheet must not cancel a start")
                starts[index].end(with: previewSession(port: 8_000 + index))
                await waits[index].value
            }
            XCTAssertEqual(opened, [], "order \(order)")
            XCTAssertEqual(ended, order, "each start must release its own button")

            newStart.end(with: previewSession(port: 9_000))
            await newWait.value
            XCTAssertEqual(opened, [9_000], "order \(order)")
        }
    }

    func testFirstPreviewToEndOpensAloneInEitherOrder() async {
        for order in [[0, 1], [1, 0]] {
            let starts = [SuspendedStart(), SuspendedStart()]
            let previews = ForwardPreviewWaits()
            var ended: [Int] = []
            var opened: [Int?] = []
            let waits = starts.indices.map { index in
                previews.add(starts[index].task, wanted: true, onEnd: { ended.append(index) }, open: { opened.append($0.port) })
            }

            for index in order {
                XCTAssertFalse(starts[index].task.isCancelled, "a preview must not cancel another start")
                starts[index].end(with: previewSession(port: 8_000 + index))
                await waits[index].value
            }
            XCTAssertEqual(opened, [8_000 + order[0]], "order \(order)")
            XCTAssertEqual(ended, order, "each start must release its own button")
        }
    }

    func testPreviewStillOpensAfterAFailedStartAndOneWithoutPreview() async {
        let failed = SuspendedStart(), plain = SuspendedStart(), wanted = SuspendedStart()
        let previews = ForwardPreviewWaits()
        var ended = 0
        var opened: [Int?] = []
        func add(_ start: SuspendedStart, wanted: Bool) -> Task<Void, Never> {
            previews.add(start.task, wanted: wanted, onEnd: { ended += 1 }, open: { opened.append($0.port) })
        }
        let waits = [add(failed, wanted: true), add(plain, wanted: false), add(wanted, wanted: true)]

        failed.end(with: nil)
        await waits[0].value
        plain.end(with: previewSession(port: 8_001))
        await waits[1].value
        XCTAssertEqual(opened, [])

        wanted.end(with: previewSession(port: 8_002))
        await waits[2].value
        XCTAssertEqual(opened, [8_002])
        XCTAssertEqual(ended, 3)
    }

    func testPreviewThatArrivesWhileTheSheetClosesIsIgnored() throws {
        let chosen = try XCTUnwrap(URL(string: "http://127.0.0.1:8000/"))
        let late = try XCTUnwrap(URL(string: "http://127.0.0.1:8001/"))
        var sheet = ForwardsSheetState()

        sheet.isPresented = true
        sheet.choosePreview(chosen)
        XCTAssertFalse(sheet.isPresented, "a preview closes the sheet")
        sheet.choosePreview(late)
        XCTAssertEqual(sheet.takePreview(), chosen, "a late preview must not replace the chosen one")
        XCTAssertNil(sheet.takePreview())

        // Closed with Done: neither this dismissal nor the next one opens a preview.
        sheet.isPresented = true
        sheet.isPresented = false
        sheet.choosePreview(late)
        XCTAssertNil(sheet.takePreview())
        sheet.isPresented = true
        sheet.isPresented = false
        XCTAssertNil(sheet.takePreview())
    }

    // MARK: Ports

    func testFormRefusesPortZeroAndOnlyAPreviewMayLeaveThePortEmpty() {
        XCTAssertNil(ForwardsView.bindPort(from: "0", preview: false))
        XCTAssertNil(ForwardsView.bindPort(from: "0", preview: true))
        XCTAssertNil(ForwardsView.bindPort(from: "65536", preview: false))
        XCTAssertNil(ForwardsView.bindPort(from: "", preview: false))
        XCTAssertEqual(ForwardsView.bindPort(from: "", preview: true), 0)
        XCTAssertEqual(ForwardsView.bindPort(from: " 8080 ", preview: false), 8080)
    }

    func testFreePortChosenAtTheStartCanBeRestored() {
        let preview = ForwardSession(
            handle: SSHForwardHandle(boundAddress: "127.0.0.1", boundPort: 49_152),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "db", targetPort: 80),
            source: .preview
        )
        XCTAssertEqual(preview.forward.bindPort, 49_152)
        XCTAssertEqual(ForwardRecoveryPlanner.decision(for: preview.forward).action, .restore)
    }

    func testSocksHintNamesAnAddressThatAnotherAppCanReach() {
        let hint = ForwardsView.socksHint(bindAddress: "0.0.0.0", bindPort: "1080")
        XCTAssertTrue(hint.contains("SOCKS5"), hint)
        XCTAssertTrue(hint.contains("127.0.0.1"), hint)
        XCTAssertTrue(hint.contains("1080"), hint)
    }

    // MARK: Other devices

    func testConsentToOtherDevicesIsRememberedPerForwardAndServer() throws {
        let suite = "ForwardPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let serverID = UUID()
        func isApproved(_ forward: SSHForward, _ id: UUID) -> Bool {
            ForwardExposureApproval.isApproved(forward, serverID: id, defaults: defaults)
        }
        var open = local
        open.bindAddress = "0.0.0.0"

        XCTAssertTrue(isApproved(local, serverID), "a forward on this device needs no consent")
        XCTAssertFalse(isApproved(open, serverID))

        ForwardExposureApproval.approve(open, serverID: serverID, defaults: defaults)
        XCTAssertTrue(isApproved(open, serverID))
        XCTAssertFalse(isApproved(open, UUID()), "consent for one server must not cover another")
        var otherTarget = open
        otherTarget.targetHost = "other"
        XCTAssertFalse(isApproved(otherTarget, serverID))
    }

    // MARK: Save to Server

    private func savedServer() throws -> (ServerProfile, ModelContext) {
        let schema = Schema([ServerProfile.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        let server = ServerProfile(name: "Prod", hostname: "h.test", username: "ada")
        context.insert(server)
        try context.save()
        return (server, context)
    }

    func testRunningForwardIsSavedToItsServerOnce() throws {
        let (server, context) = try savedServer()
        let running = session(local)
        // Before the first save, when only the state can speak against it.
        for status in [ForwardSession.Status.inactive, .error] {
            XCTAssertFalse(SavedForwards.canSave(session(local, status: status), to: server), status.rawValue)
        }
        XCTAssertTrue(SavedForwards.canSave(running, to: server))

        try SavedForwards.save(running.forward, to: server)
        try SavedForwards.save(running.forward, to: server)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(server.portForwards.map(\.summary), ["L 127.0.0.1:8080 → db:5432"])
        XCTAssertFalse(SavedForwards.canSave(running, to: server))
    }

    func testForwardIsNotListedAsSavedWhenTheSaveFails() throws {
        struct SaveFailure: Error {}
        let (server, context) = try savedServer()
        XCTAssertThrowsError(try SavedForwards.save(local, to: server) { _ in throw SaveFailure() })
        XCTAssertEqual(server.portForwards, [])
        withExtendedLifetime(context) {}
    }

    func testOneOffServerHasNothingToSaveAForwardTo() {
        let oneOff = ServerProfile(name: "Quick", hostname: "h.test", username: "ada")
        XCTAssertFalse(SavedForwards.canSave(session(local), to: oneOff))
    }
}
