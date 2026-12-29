import SSHCore
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class OverwritePromptQueueTests: XCTestCase {
    func testPromptsQueueAndResolveOnce() async throws {
        let registry = TransferEngineRegistry()
        let first = Task { await registry.presentOverwritePrompt(path: "/a", batchSize: 1) }
        let second = Task { await registry.presentOverwritePrompt(path: "/b", batchSize: 1) }
        try await waitUntil { registry.overwritePrompt?.path == "/a" }

        let firstID = try XCTUnwrap(registry.overwritePrompt?.id)
        registry.resolveOverwritePrompt(id: firstID, with: .overwrite(applyToAll: false))
        // A late swipe-dismiss for the same prompt must not touch the next one.
        registry.resolveOverwritePrompt(id: firstID, with: .cancel)

        XCTAssertEqual(registry.overwritePrompt?.path, "/b")
        let secondID = try XCTUnwrap(registry.overwritePrompt?.id)
        registry.resolveOverwritePrompt(id: secondID, with: .rename(applyToAll: true))

        let firstDecision = await first.value
        let secondDecision = await second.value
        XCTAssertEqual(firstDecision, .overwrite(applyToAll: false))
        XCTAssertEqual(secondDecision, .rename(applyToAll: true))
        XCTAssertNil(registry.overwritePrompt)
    }

    func testCancelledTaskResolvesPromptAsCancel() async throws {
        let registry = TransferEngineRegistry()
        let waiting = Task { await registry.presentOverwritePrompt(path: "/a", batchSize: 1) }
        try await waitUntil { registry.overwritePrompt != nil }

        waiting.cancel()

        let decision = await waiting.value
        XCTAssertEqual(decision, .cancel)
        try await waitUntil { registry.overwritePrompt == nil }
    }

    func testRegistryDownloadWaitsForPromptThenKeepsBothFiles() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: AppModeManager.demoModeDefaultsKey)
        defaults.set(true, forKey: AppModeManager.demoModeDefaultsKey)
        defer { defaults.set(previous, forKey: AppModeManager.demoModeDefaultsKey) }

        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("overwrite-prompt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = TransferEngineRegistry()
        registry.downloadRoots = [directory]
        let engine = registry.engine(
            forServerID: UUID().uuidString,
            host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
            auth: .none,
            modelContext: container.mainContext
        )
        defer { engine.testTearDown() }
        let destination = directory.appendingPathComponent("todo.md")
        try Data("keep".utf8).write(to: destination)

        engine.enqueueDownload(remotePath: "/home/demo/notes/todo.md", to: destination)
        try await waitUntil { registry.overwritePrompt != nil }
        let prompt = try XCTUnwrap(registry.overwritePrompt)
        XCTAssertEqual(prompt.path, destination.path)
        registry.resolveOverwritePrompt(id: prompt.id, with: .rename(applyToAll: false))

        try await waitUntil { !engine.recent.isEmpty }
        let record = try XCTUnwrap(engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified, record.failureReason ?? "")
        XCTAssertEqual(record.localPath, directory.appendingPathComponent("todo (1).md").path)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "keep")
    }

    func testStoppingAllEnginesCancelsTransfersAndForgetsLogins() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: AppModeManager.demoModeDefaultsKey)
        defaults.set(true, forKey: AppModeManager.demoModeDefaultsKey)
        defer { defaults.set(previous, forKey: AppModeManager.demoModeDefaultsKey) }

        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("stop-engines-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = TransferEngineRegistry()
        registry.downloadRoots = [directory]
        let engine = registry.engine(
            forServerID: UUID().uuidString,
            host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
            auth: .password("synthetic"),
            modelContext: container.mainContext
        )
        defer { engine.testTearDown() }
        let destination = directory.appendingPathComponent("todo.md")
        try Data("keep".utf8).write(to: destination)
        // The first transfer waits for an answer and holds the second one.
        engine.enqueueDownload(remotePath: "/home/demo/notes/todo.md", to: destination)
        engine.enqueueDownload(remotePath: "/home/demo/notes/todo.md", to: directory.appendingPathComponent("todo (1).md"))
        try await waitUntil { registry.overwritePrompt != nil }

        await registry.stopAndRemoveAllEngines()

        XCTAssertTrue(registry.engineList.isEmpty)
        XCTAssertNil(registry.overwritePrompt)
        XCTAssertFalse(engine.isWorkerRunning)
        XCTAssertTrue(engine.active.isEmpty)
        if case .none = engine.auth {} else { XCTFail("The engine still holds its login") }
        let records = try container.mainContext.fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(records.map(\.state), [.cancelled, .cancelled])

        // A view can still hold the old engine.
        engine.enqueueDownload(remotePath: "/home/demo/notes/todo.md", to: destination)
        XCTAssertTrue(engine.active.isEmpty)
        XCTAssertFalse(engine.isWorkerRunning)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "keep")
    }

    func testRemovingTheEngineOfADeletedServerLeavesTheOthersAlone() async throws {
        let previous = UserDefaults.standard.object(forKey: AppModeManager.demoModeDefaultsKey)
        UserDefaults.standard.set(true, forKey: AppModeManager.demoModeDefaultsKey)
        defer { UserDefaults.standard.set(previous, forKey: AppModeManager.demoModeDefaultsKey) }
        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let directory = try makeOwnedFolder()
        let sandbox = DemoSandbox(rootURL: directory.appendingPathComponent("Demo", isDirectory: true))
        let context = container.mainContext
        let registry = TransferEngineRegistry()
        registry.downloadRoots = [directory]
        registry.downloadStagingRoot = directory.appendingPathComponent("Staging")
        registry.demoBackend = { _ in DemoTransferBackend(sandbox: sandbox) }
        addTeardownBlock {
            await registry.stopAndRemoveAllEngines()
            withExtendedLifetime(container) {}
        }
        var engines: [TransferEngine] = []
        for serverID in ["deleted", "kept"] {
            let record = TransferRecord(
                serverID: serverID, kind: .upload, localPath: "/tmp/a.txt", remotePath: "/a.txt", bytesTotal: 1
            )
            record.state = .completedVerified
            context.insert(record)
            engines.append(registry.engine(
                forServerID: serverID,
                host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
                auth: .password("synthetic"),
                modelContext: context
            ))
        }
        XCTAssertEqual(engines.map(\.recent.count), [1, 1])
        // Deleting a server deletes its records before its engine goes.
        for record in engines[0].recent {
            context.delete(record)
        }
        try context.save()

        registry.removeStoppedEngine(engines[0])

        XCTAssertEqual(registry.engineList.map(ObjectIdentifier.init), [ObjectIdentifier(engines[1])])
        XCTAssertTrue(engines[0].recent.isEmpty)
        if case .none = engines[0].auth {} else { XCTFail("The engine still holds its login") }
        XCTAssertEqual(engines[1].recent.count, 1)
        if case .password = engines[1].auth {} else { XCTFail("The other engine lost its login") }
        // A real overwrite wait holds the first download in flight with a second one queued.
        let kept = engines[1]
        let existing = directory.appendingPathComponent("keep.md")
        try Data("keep".utf8).write(to: existing)
        kept.enqueueDownloads([
            ("/home/demo/notes/todo.md", existing),
            ("/home/demo/notes/todo.md", directory.appendingPathComponent("next.md")),
        ])
        try await waitUntil { registry.overwritePrompt?.path == existing.path }
        let records = kept.active
        XCTAssertEqual(records.map(\.state), [.running, .queued])
        XCTAssertTrue(kept.isWorkerRunning)

        registry.livenessGuard.expireBackgroundTask()

        try await waitUntil { registry.overwritePrompt == nil }
        XCTAssertFalse(kept.isWorkerRunning)
        XCTAssertEqual(kept.active.map(\.id), records.map(\.id))
        XCTAssertEqual(records.map(\.state), [.queued, .queued])
        XCTAssertEqual(records.map(\.failureReason), ["backgroundExpired", nil])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep")

        // Both records are still present when the queue is resumed.
        kept.startQueuedTransfers()
        try await waitUntil { registry.overwritePrompt?.path == existing.path }
        XCTAssertEqual(kept.active.map(\.id), records.map(\.id))
    }

    func testCancellingAllStillReachesTheQueueAfterAnotherEngineIsRemoved() async throws {
        let fixture = try makeTwoServers()
        fixture.registry.removeStoppedEngine(fixture.first)
        try fixture.downloadOntoExisting(["running.md", "queued.md"], existing: ["running.md"], with: fixture.second)
        try await waitUntil { fixture.registry.overwritePrompt?.path == fixture.path("running.md") }
        let records = fixture.second.active
        XCTAssertEqual(records.map(\.state), [.running, .queued])

        fixture.registry.livenessGuard.cancelAllActive()

        try await waitUntil { fixture.registry.overwritePrompt == nil }
        XCTAssertFalse(fixture.second.isWorkerRunning)
        XCTAssertTrue(fixture.second.active.isEmpty)
        XCTAssertEqual(records.map(\.state), [.cancelled, .cancelled])
    }

    // MARK: - Cancelling one row

    func testCancellingARowWithdrawsItsQuestionFromTheQueue() async throws {
        let fixture = try makeTwoServers()
        let registry = fixture.registry
        try fixture.downloadOntoExisting(["shown.md"], with: fixture.first)
        try await waitUntil { registry.overwritePrompt != nil }
        let shown = try XCTUnwrap(registry.overwritePrompt)
        try fixture.downloadOntoExisting(["waiting.md", "next.md"], with: fixture.second)
        try await waitUntil { fixture.second.active.first?.state == .running }
        // Nothing shows a question that waits behind another one.
        try await Task.sleep(nanoseconds: 100_000_000)

        let waiting = try XCTUnwrap(fixture.second.active.first)
        fixture.second.cancel(recordID: waiting.id)

        try await waitUntil { fixture.second.active.first?.state == .running }
        XCTAssertEqual(waiting.state, .cancelled)
        XCTAssertEqual(registry.overwritePrompt?.id, shown.id, "the question of the other server stays")
        // A swipe ends a question as Cancel.
        registry.resolveOverwritePrompt(id: shown.id, with: .cancel)
        try await waitUntil { registry.overwritePrompt != nil }
        let next = try XCTUnwrap(registry.overwritePrompt)
        XCTAssertEqual(next.path, fixture.path("next.md"), "the question of the cancelled row must not appear")
        registry.resolveOverwritePrompt(id: next.id, with: .rename(applyToAll: false))

        try await waitUntil { fixture.first.active.isEmpty && fixture.second.active.isEmpty }
        XCTAssertNil(registry.overwritePrompt)
        XCTAssertEqual(fixture.first.recent.map(\.state), [.cancelled])
        XCTAssertEqual(fixture.second.recent.map(\.state), [.completedVerified, .cancelled])
        for name in ["shown.md", "waiting.md", "next.md"] {
            XCTAssertEqual(try String(contentsOfFile: fixture.path(name), encoding: .utf8), "keep")
        }
    }

    func testCancellingTheRowOfTheShownQuestionMovesOn() async throws {
        let fixture = try makeTwoServers()
        let registry = fixture.registry
        try fixture.downloadOntoExisting(["shown.md", "free.md"], existing: ["shown.md"], with: fixture.first)
        try await waitUntil { registry.overwritePrompt != nil }
        let shown = try XCTUnwrap(registry.overwritePrompt)
        try fixture.downloadOntoExisting(["other.md"], with: fixture.second)
        try await waitUntil { fixture.second.active.first?.state == .running }

        fixture.first.cancel(recordID: try XCTUnwrap(fixture.first.active.first).id)

        try await waitUntil { fixture.first.active.isEmpty }
        XCTAssertEqual(fixture.first.recent.map(\.state), [.completedVerified, .cancelled])
        try await waitUntil { registry.overwritePrompt?.path == fixture.path("other.md") }
        // The closing sheet still reports its end.
        registry.resolveOverwritePrompt(id: shown.id, with: .skipAll)
        let other = try XCTUnwrap(registry.overwritePrompt)
        XCTAssertEqual(other.path, fixture.path("other.md"))
        registry.resolveOverwritePrompt(id: other.id, with: .rename(applyToAll: false))
        try await waitUntil { fixture.second.active.isEmpty }
        XCTAssertEqual(fixture.second.recent.map(\.state), [.completedVerified])
        XCTAssertEqual(try String(contentsOfFile: fixture.path("shown.md"), encoding: .utf8), "keep")
    }

    func testAnswerThatCrossesACancelledRowDoesNotCountForItsBatch() async throws {
        for late in [OverwritePolicy.UIDecision.overwrite(applyToAll: true), .rename(applyToAll: true), .skipAll] {
            let fixture = try makeTwoServers()
            let registry = fixture.registry
            try fixture.downloadOntoExisting(["cancelled.md", "sibling.md"], with: fixture.first)
            try await waitUntil { registry.overwritePrompt != nil }
            let prompt = try XCTUnwrap(registry.overwritePrompt)

            // Both reach the main actor before the withdrawal does.
            fixture.first.cancel(recordID: try XCTUnwrap(fixture.first.active.first).id)
            registry.resolveOverwritePrompt(id: prompt.id, with: late)

            try await waitUntil { registry.overwritePrompt != nil || fixture.first.active.isEmpty }
            let sibling = try XCTUnwrap(registry.overwritePrompt, "\(late) reached the next row")
            XCTAssertEqual(sibling.path, fixture.path("sibling.md"))
            registry.resolveOverwritePrompt(id: sibling.id, with: .cancel)
            try await waitUntil { fixture.first.active.isEmpty }
            XCTAssertEqual(fixture.first.recent.map(\.state), [.cancelled, .cancelled])
            XCTAssertEqual(try String(contentsOfFile: fixture.path("sibling.md"), encoding: .utf8), "keep")
        }
    }

    func testRetryRightAfterCancelAsksAgain() async throws {
        let fixture = try makeTwoServers()
        let registry = fixture.registry
        try fixture.downloadOntoExisting(["again.md"], with: fixture.first)
        try await waitUntil { registry.overwritePrompt != nil }
        let withdrawn = try XCTUnwrap(registry.overwritePrompt)
        let record = try XCTUnwrap(fixture.first.active.first)

        fixture.first.cancel(recordID: record.id)
        fixture.first.retry(record)

        try await waitUntil {
            fixture.first.active.isEmpty
                || registry.overwritePrompt.map { $0.id != withdrawn.id } == true
        }
        let asked = try XCTUnwrap(registry.overwritePrompt, "the end of the old question must not cancel the retry")
        registry.resolveOverwritePrompt(id: asked.id, with: .rename(applyToAll: false))
        try await waitUntil { fixture.first.active.isEmpty }
        XCTAssertEqual(record.state, .completedVerified, record.failureReason ?? "")
    }

    func testPauseAndCancelAllWithdrawOnlyTheQuestionsOfTheirServer() async throws {
        let fixture = try makeTwoServers()
        let registry = fixture.registry
        try fixture.downloadOntoExisting(["paused.md"], with: fixture.first)
        try await waitUntil { registry.overwritePrompt != nil }
        let paused = try XCTUnwrap(registry.overwritePrompt)
        try fixture.downloadOntoExisting(["other.md"], with: fixture.second)
        try await waitUntil { fixture.second.active.first?.state == .running }

        fixture.first.pauseForBackgroundExpiration()

        try await waitUntil { registry.overwritePrompt?.path == fixture.path("other.md") }
        XCTAssertEqual(fixture.first.active.map(\.state), [.queued], "a pause is no cancellation")
        fixture.first.startQueuedTransfers()
        try await waitUntil { fixture.first.active.first?.state == .running }
        try await Task.sleep(nanoseconds: 100_000_000)

        fixture.second.cancelAll()

        try await waitUntil { registry.overwritePrompt?.path == fixture.path("paused.md") }
        XCTAssertNotEqual(registry.overwritePrompt?.id, paused.id)
        XCTAssertEqual(fixture.second.recent.map(\.state), [.cancelled])
        fixture.first.cancelAll()
        try await waitUntil { registry.overwritePrompt == nil }
        XCTAssertEqual(fixture.first.recent.map(\.state), [.cancelled])
    }

    /// Two servers of one registry in demo mode, so that nothing needs a network.
    @MainActor
    private struct TwoServers {
        let registry: TransferEngineRegistry
        let directory: URL
        let remote: URL
        let container: ModelContainer
        let first: TransferEngine
        let second: TransferEngine

        func path(_ name: String) -> String { directory.appendingPathComponent(name).path }

        /// Queues one batch, in this order. Every name in `existing`, or all of
        /// them, is taken by a file that says "keep".
        func downloadOntoExisting(_ names: [String], existing: [String]? = nil, with engine: TransferEngine) throws {
            for name in existing ?? names {
                try Data("keep".utf8).write(to: directory.appendingPathComponent(name))
            }
            for name in names {
                try Data("new".utf8).write(to: remote.appendingPathComponent(name))
            }
            engine.enqueueDownloads(names.map {
                (remotePath: "\(DemoServer.remoteHome)/prompts/\($0)",
                 localFinal: directory.appendingPathComponent($0))
            })
        }
    }

    private func makeTwoServers() throws -> TwoServers {
        let previous = UserDefaults.standard.object(forKey: AppModeManager.demoModeDefaultsKey) as? Bool
        UserDefaults.standard.set(true, forKey: AppModeManager.demoModeDefaultsKey)
        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let directory = try makeOwnedFolder()
        let sandbox = DemoSandbox(rootURL: directory.appendingPathComponent("Demo", isDirectory: true))
        try sandbox.prepare()
        let remote = sandbox.homeURL.appendingPathComponent("prompts", isDirectory: true)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        let registry = TransferEngineRegistry()
        registry.downloadRoots = [directory]
        registry.downloadStagingRoot = directory.appendingPathComponent("Staging")
        registry.demoBackend = { _ in DemoTransferBackend(sandbox: sandbox) }
        let engines = ["first", "second"].map { name in
            registry.engine(
                forServerID: "\(name)-\(directory.lastPathComponent)",
                host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
                auth: .none,
                modelContext: container.mainContext
            )
        }
        addTeardownBlock {
            await registry.stopAndRemoveAllEngines()
            await MainActor.run { UserDefaults.standard.set(previous, forKey: AppModeManager.demoModeDefaultsKey) }
        }
        return TwoServers(
            registry: registry, directory: directory, remote: remote, container: container, first: engines[0], second: engines[1]
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 10,
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for condition", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

@MainActor
final class OverwriteSheetDisplayPathTests: XCTestCase {
    func testLocalPathIsShownFromAppContainer() {
        let container = "/private/var/mobile/Containers/Data/Application/ABC"
        XCTAssertEqual(
            OverwriteSheet.displayPath("\(container)/Downloads/report.txt", containerPath: container),
            "Downloads/report.txt"
        )
    }

    func testRemotePathIsUnchanged() {
        XCTAssertEqual(
            OverwriteSheet.displayPath("/home/demo/report.txt", containerPath: "/private/var/mobile/Containers/Data/Application/ABC"),
            "/home/demo/report.txt"
        )
    }

    func testContainerItselfIsUnchanged() {
        XCTAssertEqual(OverwriteSheet.displayPath("/tmp/app", containerPath: "/tmp/app"), "/tmp/app")
    }
}
