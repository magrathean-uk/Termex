import Foundation
import XCTest
@testable import Termex

@MainActor
final class DiagnosticsDeletionTests: XCTestCase {
    private struct Failure: LocalizedError {
        var errorDescription: String? { "Not permitted." }
    }

    private let defaults = MemoryDefaults().adapter

    private lazy var events = SessionEventStore(defaults: defaults)

    private let inputs = DiagnosticsArchiveBuilder.Inputs()
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = try makeOwnedFolder()
    }

    // MARK: - Session events

    func testDeletedEventsStayAwayWhenAWriteWasStillWaiting() async throws {
        let store = SessionEventStore(defaults: defaults, persistDelay: .milliseconds(1))
        store.record(serverID: UUID(), kind: "old", message: "saved")
        let wasSaved = await eventually { self.savedKinds() == ["old"] }
        XCTAssertTrue(wasSaved)
        let sleeping = SessionEventStore(defaults: defaults, persistDelay: .milliseconds(100))
        XCTAssertEqual(sleeping.events.map(\.kind), ["old"])
        sleeping.record(serverID: UUID(), kind: "waiting", message: "not saved yet")

        sleeping.clearAll()

        XCTAssertEqual(savedKinds(), [], "the app can end right after the deletion")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(savedKinds(), [])
    }

    func testDeletedEventsStayAwayWhenAWriteWasQueued() async throws {
        let queue = DispatchQueue(label: "DiagnosticsDeletionTests")
        let release = DispatchSemaphore(value: 0)
        queue.async { release.wait() }
        let store = SessionEventStore(defaults: defaults, persistDelay: .milliseconds(1), persistenceQueue: queue)
        store.record(serverID: UUID(), kind: "queued", message: "on its way")
        // Long enough for the write to stand behind the held work.
        try await Task.sleep(for: .milliseconds(100))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { release.signal() }

        store.clearAll()

        // Whatever stood on the queue has run after this.
        queue.sync {}
        XCTAssertEqual(savedKinds(), [])
        store.record(serverID: UUID(), kind: "new", message: "after the deletion")
        let savesAgain = await eventually { self.savedKinds() == ["new"] }
        XCTAssertTrue(savesAgain)
    }

    private func savedKinds() -> [String] {
        SessionEventStore(defaults: defaults).events.map(\.kind)
    }

    // MARK: - Bundles

    /// Held once after the diagnostics are redacted, and once after the bundle is on disk.
    func testBundleIsNotHandedOutAfterADeletion() async throws {
        for held in [DiagnosticsArchiveBuilder.BuildStep.redacted, .written] {
            let gate = Gate()
            let build = Task {
                try await DiagnosticsArchiveBuilder.buildArchiveInBackground(for: Self.request, in: folder, inputs: inputs) { step in
                    if step == held { await gate.wait() }
                }
            }
            await gate.waitUntilReached()
            XCTAssertEqual(try bundles().count, held == .written ? 1 : 0)

            try deleteDiagnostics()
            XCTAssertEqual(try bundles(), [])
            await gate.open()

            do {
                _ = try await build.value
                XCTFail("The bundle holds deleted diagnostics.")
            } catch is DiagnosticsDeletedMeanwhileError {}
            XCTAssertEqual(try bundles(), [])
        }

        let fresh = try await DiagnosticsArchiveBuilder.buildArchiveInBackground(for: Self.request, in: folder, inputs: inputs)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    /// The app can end before the main actor looks at the bundle, so the write itself has to stop.
    func testDeletedDiagnosticsAreNotWrittenAgain() async throws {
        let redacted = Gate()
        let written = Gate()
        let build = Task {
            try await DiagnosticsArchiveBuilder.buildArchiveInBackground(for: Self.request, in: folder, inputs: inputs) { step in
                switch step {
                case .redacted: await redacted.wait()
                case .written: await written.open()
                }
            }
        }
        await redacted.waitUntilReached()
        try deleteDiagnostics()

        await redacted.open()

        _ = await build.result
        let reachedTheDisk = await written.isOpen
        XCTAssertFalse(reachedTheDisk)
    }

    func testDeletingOneStoreDoesNotCancelAnotherStoresExport() async throws {
        let otherFolder = try makeOwnedFolder()
        let otherInputs = DiagnosticsArchiveBuilder.Inputs()
        let gate = Gate()
        let build = Task {
            try await DiagnosticsArchiveBuilder.buildArchiveInBackground(
                for: Self.request, in: otherFolder, inputs: otherInputs
            ) { step in
                if step == .redacted { await gate.wait() }
            }
        }
        await gate.waitUntilReached()
        do {
            try deleteDiagnostics()
        } catch {
            await gate.open()
            throw error
        }
        await gate.open()
        let exported = try await build.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.path))
    }

    func testCancelledBundleLeavesNoFile() async throws {
        let gate = Gate()
        let build = Task {
            try await DiagnosticsArchiveBuilder.buildArchiveInBackground(for: Self.request, in: folder, inputs: inputs) { step in
                if step == .written { await gate.wait() }
            }
        }
        await gate.waitUntilReached()

        build.cancel()
        await gate.open()

        do {
            _ = try await build.value
            XCTFail("A cancelled bundle must not be handed out.")
        } catch is CancellationError {}
        XCTAssertEqual(try bundles(), [])
    }

    func testDeletionReportsALogThatStaysAndDeletesTheRest() throws {
        _ = try DiagnosticsArchiveBuilder.buildArchive(for: Self.request, in: folder, inputs: inputs)
        events.record(serverID: UUID(), kind: "old", message: "deleted too")

        XCTAssertThrowsError(try deleteDiagnostics(clearLog: { throw Failure() })) {
            XCTAssertEqual(($0 as? DiagnosticsDeletionError)?.reasons, ["The app log: Not permitted."])
        }

        XCTAssertEqual(events.events.map(\.kind), [])
        XCTAssertEqual(try bundles(), [])
        XCTAssertNoThrow(try deleteDiagnostics())
    }

    func testDeletionReportsABundleThatStaysAndDeletesTheRest() throws {
        let stuck = try DiagnosticsArchiveBuilder.buildArchive(for: Self.request(scope: "stuck"), in: folder, inputs: inputs)
        _ = try DiagnosticsArchiveBuilder.buildArchive(for: Self.request(scope: "other"), in: folder, inputs: inputs)

        XCTAssertThrowsError(
            try deleteDiagnostics(removeItem: { item in
                if item == stuck.deletingLastPathComponent() { throw Failure() }
                try FileManager.default.removeItem(at: item)
            })
        ) {
            XCTAssertEqual(($0 as? DiagnosticsDeletionError)?.reasons, ["A bundle: Not permitted."])
        }

        XCTAssertEqual(try bundles(), [stuck.lastPathComponent])
        XCTAssertNoThrow(try deleteDiagnostics())
        XCTAssertEqual(try bundles(), [])
    }

    /// Deletes what this test made. The events, log and bundles of the app that runs the tests stay.
    private func deleteDiagnostics(
        clearLog: () throws -> Void = {},
        removeItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        try DiagnosticsArchiveBuilder.clearStoredDiagnostics(
            in: folder, inputs: inputs, clearStores: { events.clearAll() }, clearLog: clearLog, removeItem: removeItem
        )
    }

    private static let request = request(scope: "app")

    private static func request(scope: String) -> DiagnosticsArchiveRequest {
        DiagnosticsArchiveRequest(scopeName: scope, serverID: nil, connectionReport: nil, transcript: nil)
    }

    private func bundles() throws -> [String] {
        let directories = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return try directories.flatMap { directory in
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
        }.sorted()
    }

    // MARK: - Share sheet

    func testLateBundleDoesNotReplaceTheFileThatIsShared() async throws {
        let gate = Gate()
        let late = try makeFile("bundle")
        let transcript = try makeFile("transcript")
        let export = ShareExport()
        export.prepare({ await gate.wait(); return late }, onFailure: { _ in XCTFail("No error to show.") })
        await gate.waitUntilReached()
        XCTAssertTrue(export.isPreparing)

        export.share(transcript)
        XCTAssertFalse(export.isPreparing)
        await gate.open()

        let isGone = await eventually { !FileManager.default.fileExists(atPath: late.path) }
        XCTAssertTrue(isGone)
        XCTAssertEqual(export.url, transcript)
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcript.path))
        export.finishSharing()
        XCTAssertNil(export.url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: transcript.path))
    }

    func testBundleOfAClosedScreenIsDeletedButASharedOneStays() async throws {
        let gate = Gate()
        let late = try makeFile("bundle")
        let export = ShareExport()
        export.prepare({ await gate.wait(); return late }, onFailure: { _ in XCTFail("No error to show.") })
        await gate.waitUntilReached()

        export.cancelPreparation()
        await gate.open()

        let isGone = await eventually { !FileManager.default.fileExists(atPath: late.path) }
        XCTAssertTrue(isGone)
        XCTAssertNil(export.url)

        let wanted = try makeFile("wanted")
        export.prepare({ wanted }, onFailure: { _ in XCTFail("No error to show.") })
        let isShared = await eventually { export.url == wanted }
        XCTAssertTrue(isShared)
        XCTAssertFalse(export.isPreparing)
        export.cancelPreparation()
        XCTAssertEqual(export.url, wanted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: wanted.path))
        export.finishSharing()
    }

    func testBundleIsDeletedWhenItsScreenIsGoneAltogether() async throws {
        let gate = Gate()
        let late = try makeFile("bundle")
        var export: ShareExport? = ShareExport()
        export?.prepare({ await gate.wait(); return late }, onFailure: { _ in XCTFail("No error to show.") })
        await gate.waitUntilReached()

        export = nil
        await gate.open()

        let isGone = await eventually { !FileManager.default.fileExists(atPath: late.path) }
        XCTAssertTrue(isGone)
    }

    private func makeFile(_ name: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try Data(name.utf8).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

private final class MemoryDefaults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    var adapter: DefaultsAdapter {
        var adapter = DefaultsAdapter.live
        adapter.data = { [self] key in lock.withLock { values[key] } }
        adapter.setData = { [self] data, key in lock.withLock { values[key] = data } }
        adapter.remove = { [self] key in lock.withLock { _ = values.removeValue(forKey: key) } }
        return adapter
    }
}

/// Holds one piece of work until the test lets it go on.
private actor Gate {
    private(set) var isOpen = false
    private var isReached = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        isReached = true
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func waitUntilReached() async {
        while !isReached { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
