import SSHCore
import SwiftData
import XCTest
@testable import Termex

/// Covers the iOS 26 hardening pass: the shortcut-snippet expiry guard, the
/// tmux-marker prefilter, the size-proportional integrity-verify timeout, and
/// transfers that meet a launch, a background pause or the deletion of their server.
final class Phase0HardeningTests: XCTestCase {
    private func makeShortcutStore() -> TermexShortcutRequestStore {
        TermexShortcutRequestStore(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
    }

    func testPendingSnippetExpiresAfterWindow() {
        let store = makeShortcutStore()
        let serverID = UUID()
        let snippetID = UUID()
        let now = Date()

        store.request(.runSnippet(serverID: serverID, snippetID: snippetID), now: now)
        guard case .request(let fresh) = store.consumePending(now: now.addingTimeInterval(5)) else {
            return XCTFail("fresh request should be delivered")
        }
        store.activate(fresh)
        guard case .pending = store.activeStatus(for: serverID, now: now.addingTimeInterval(5)) else {
            return XCTFail("active request should be pending")
        }
        let late = now.addingTimeInterval(TermexShortcutRequestStore.requestExpiry + 1)
        guard case .expired = store.activeStatus(for: serverID, now: late) else {
            return XCTFail("stale active request should report expiry")
        }
        XCTAssertNil(store.claim(requestID: fresh.id, serverID: serverID, now: late))
    }

    func testPendingServerOpenRequestExpires() {
        let store = makeShortcutStore()
        let now = Date()
        store.requestOpen(serverID: UUID(), now: now)
        guard case .expired = store.consumePending(now: now.addingTimeInterval(TermexShortcutRequestStore.requestExpiry + 1)) else {
            return XCTFail("server-open request must expire")
        }
        XCTAssertEqual(store.consumePending(), .none, "an expired request is still consumed once")
    }

    func testRequestIsConsumedAndClaimedOnce() {
        let store = makeShortcutStore()
        let serverID = UUID()
        store.request(.runSnippet(serverID: serverID, snippetID: UUID()))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        XCTAssertEqual(store.consumePending(), .none)
        store.activate(envelope)
        XCTAssertNotNil(store.claim(requestID: envelope.id, serverID: serverID))
        XCTAssertNil(store.claim(requestID: envelope.id, serverID: serverID))
    }

    func testSupersededRequestCannotBeClaimed() {
        let store = makeShortcutStore()
        let serverA = UUID()
        store.request(.runSnippet(serverID: serverA, snippetID: UUID()))
        guard case .request(let first) = store.consumePending() else { return XCTFail("expected request") }
        store.activate(first)

        // A newer request supersedes the active one, even before it is consumed.
        store.request(.openServer(serverID: UUID()))
        XCTAssertNil(store.claim(requestID: first.id, serverID: serverA))
        XCTAssertEqual(store.activeStatus(for: serverA), .unavailable)
    }

    func testOlderRequestCannotReplaceANewerOneWhenItIsActivatedLate() {
        let store = makeShortcutStore()
        let serverA = UUID()
        let serverB = UUID()
        store.request(.runSnippet(serverID: serverA, snippetID: UUID()))
        guard case .request(let older) = store.consumePending() else { return XCTFail("expected request") }
        XCTAssertFalse(store.isSuperseded(older))
        store.request(.runSnippet(serverID: serverB, snippetID: UUID()))
        XCTAssertTrue(store.isSuperseded(older))

        store.activate(older)
        XCTAssertNil(store.claim(requestID: older.id, serverID: serverA), "the newer request was waiting")

        guard case .request(let newer) = store.consumePending() else { return XCTFail("the newer request was lost") }
        store.activate(newer)
        store.activate(older)
        XCTAssertNil(store.claim(requestID: older.id, serverID: serverA), "the newer request was active")
        XCTAssertNotNil(store.claim(requestID: newer.id, serverID: serverB))

        store.activate(older)
        XCTAssertNil(store.activeEnvelope(), "the newer request was delivered")
    }

    func testOnlyTheNewestRequestIsHandedOver() {
        let store = makeShortcutStore()
        let server = UUID()
        store.requestOpen(serverID: UUID())
        guard case .request(let older) = store.consumePending() else { return XCTFail("expected request") }
        store.request(.runSnippet(serverID: server, snippetID: UUID()))
        XCTAssertFalse(store.handOver(older), "an older request would open its server over the newer one")
        guard case .request(let newer) = store.consumePending() else { return XCTFail("expected request") }
        XCTAssertFalse(store.handOver(older), "the newer request is on its way in another window")

        XCTAssertTrue(store.handOver(newer))
        XCTAssertFalse(store.handOver(older))
        XCTAssertNotNil(store.claim(requestID: newer.id, serverID: server))

        store.requestOpen(serverID: server)
        guard case .request(let open) = store.consumePending() else { return XCTFail("expected request") }
        XCTAssertTrue(store.handOver(open))
        XCTAssertNil(store.activeEnvelope(), "only a snippet waits for a terminal")
    }

    @MainActor
    func testRepeatedProgressOfOneRequestIsPublishedOnce() {
        let center = ShortcutFeedbackCenter()
        let requestID = UUID()
        center.show(.progress, "Waiting for Web to connect…", requestID: requestID)
        let first = center.current?.id
        XCTAssertNotNil(first)
        for _ in 0 ..< 10 {
            center.show(.progress, "Waiting for Web to connect…", requestID: requestID)
        }
        XCTAssertEqual(center.current?.id, first)

        center.show(.progress, "Sending Uptime to Web…", requestID: requestID)
        let changedText = center.current?.id
        XCTAssertNotEqual(changedText, first)
        center.show(.progress, "Sending Uptime to Web…", requestID: UUID())
        XCTAssertNotEqual(center.current?.id, changedText, "another request has its own message")
    }

    func testSnippetRequestIsNotClaimableByAnotherServersTerminal() {
        let store = makeShortcutStore()
        let target = UUID()
        store.request(.runSnippet(serverID: target, snippetID: UUID()))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        store.activate(envelope)
        XCTAssertEqual(store.activeStatus(for: UUID()), .unavailable)
        XCTAssertNil(store.claim(requestID: envelope.id, serverID: UUID()))
        XCTAssertNotNil(store.claim(requestID: envelope.id, serverID: target))
    }

    func testDiscardActiveOnlyMatchesItsOwnRequestID() {
        let store = makeShortcutStore()
        let serverID = UUID()
        store.request(.runSnippet(serverID: serverID, snippetID: UUID()))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        store.activate(envelope)
        XCTAssertFalse(store.discardActive(requestID: UUID()))
        XCTAssertTrue(store.discardActive(requestID: envelope.id))
        XCTAssertEqual(store.activeStatus(for: serverID), .unavailable)
    }

    func testTmuxMarkerPrefilterMatchesResolve() {
        let plain = Array("ordinary shell output\r\n".utf8)
        XCTAssertFalse(TmuxAttachMonitor.mayContainMarker(plain))

        let withMarker = Array("before \(TmuxAttachResult.attached.marker) after".utf8)
        XCTAssertTrue(TmuxAttachMonitor.mayContainMarker(withMarker))
    }

    func testIntegrityVerifyTimeoutScalesWithSize() {
        XCTAssertEqual(IntegrityVerifier.timeout(forSizeBytes: nil), 15)
        XCTAssertEqual(IntegrityVerifier.timeout(forSizeBytes: 0), 15)
        // 5 GB → 15s base + ~102s.
        let large = IntegrityVerifier.timeout(forSizeBytes: 5 * 1024 * 1024 * 1024)
        XCTAssertGreaterThan(large, 100)
    }

    // MARK: - Transfers

    @MainActor
    func testStartupRepairLeavesARunningTransferAlone() throws {
        let context = try ArchiveImportFixture.makeContext()
        let serverID = UUID().uuidString
        let record = TransferRecord(
            serverID: serverID,
            kind: .upload,
            localPath: "/tmp/one.txt",
            remotePath: "/remote/one.txt",
            bytesTotal: 10
        )
        // Paused, so that the engine loads the record without starting it.
        record.state = .paused
        context.insert(record)
        try context.save()
        let registry = TransferEngineRegistry()
        let engine = registry.engine(
            forServerID: serverID,
            host: SSHHost(hostname: "host.example", username: "deploy"),
            auth: .none,
            modelContext: context
        )
        defer { engine.testTearDown() }
        record.state = .running

        XCTAssertEqual(try StartupMaintenance.run(in: context, transfers: registry).failedStaleRunningTransfers, 0)
        XCTAssertEqual(record.state, .running)

        // Without an engine that runs it, the record is left over from an earlier launch.
        XCTAssertEqual(
            try StartupMaintenance.run(in: context, transfers: TransferEngineRegistry()).failedStaleRunningTransfers, 1
        )
        XCTAssertEqual(record.state, .failed)
    }

    @MainActor
    func testUploadPausedInBackgroundResumesOnceTheNetworkIsBack() async throws {
        let backend = HeldUploadBackend()
        let network = NetworkSwitch()
        let engine = try makeUploadEngine(backend: backend, network: network)
        defer { engine.testTearDown() }
        engine.enqueueUpload(localFiles: [try makeUploadFile("one.txt")], to: "/remote")
        try await waitUntil { backend.startedPaths.count == 1 }
        XCTAssertFalse(engine.isPausedByBackgroundExpiry)

        network.isOnline = false
        engine.pauseForBackgroundExpiration()
        // The engine's own retry comes while the device is offline, and gives up.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(engine.isPausedByBackgroundExpiry)

        network.isOnline = true
        backend.release()
        engine.retryResumableTransfersIfNetworkAvailable()
        try await waitUntil { engine.recent.first?.state == .completedVerified }
        XCTAssertFalse(engine.isPausedByBackgroundExpiry)
    }

    @MainActor
    func testCancelAllAndWaitEndsTheRunningUploadAndNeverStartsTheQueuedOne() async throws {
        let backend = HeldUploadBackend()
        let engine = try makeUploadEngine(backend: backend, network: NetworkSwitch())
        defer { engine.testTearDown() }
        engine.enqueueUpload(
            localFiles: [try makeUploadFile("one.txt"), try makeUploadFile("two.txt")],
            to: "/remote"
        )
        try await waitUntil { backend.startedPaths == ["/remote/one.txt"] }

        let stopped = await engine.cancelAllAndWait()

        XCTAssertTrue(stopped)
        XCTAssertFalse(engine.isWorkerRunning)
        XCTAssertTrue(engine.active.isEmpty)
        XCTAssertEqual(backend.startedPaths, ["/remote/one.txt"])
    }

    @MainActor
    private func makeUploadEngine(backend: HeldUploadBackend, network: NetworkSwitch) throws -> TransferEngine {
        TransferEngine(
            serverID: UUID().uuidString,
            host: SSHHost(hostname: "host.example", username: "deploy"),
            auth: .none,
            modelContext: try ArchiveImportFixture.makeContext(),
            backendFactory: { _ in backend },
            livenessGuard: LivenessGuard(),
            backgroundRetryDelay: 0,
            isNetworkAvailable: { network.isOnline }
        )
    }

    private func makeUploadFile(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(name)
        try Data("sample".utf8).write(to: file)
        return file
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out", file: file, line: line) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

@MainActor
private final class NetworkSwitch {
    var isOnline = true
}

/// Keeps every upload in flight until it is cancelled or released.
private final class HeldUploadBackend: TransferBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private var released = false

    var startedPaths: [String] { lock.withLock { paths } }
    func release() { lock.withLock { released = true } }

    func uploadFile(
        local: URL,
        remoteFinal: String,
        temporaryRemote: String,
        resumeOffset: UInt64,
        overwrite: Bool,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> UploadTransferResult {
        lock.withLock { paths.append(remoteFinal) }
        while !lock.withLock({ released }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return UploadTransferResult(localHash: "abc123", verification: .verified)
    }

    func downloadFile(
        remote: String,
        localFinal: URL,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String {
        throw CocoaError(.featureUnsupported)
    }

    func homeDirectory() async throws -> String { "/home/deploy" }
    func remoteExists(_ path: String) async throws -> Bool { false }
    func remoteIsDirectory(_ path: String) async throws -> Bool { false }
    func remoteFileSize(_ path: String) async throws -> UInt64? { nil }
    func verify(remotePath: String, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome { .verified }
    func close() async {}
}
