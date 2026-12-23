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

    func testRemovingTheEngineOfADeletedServerLeavesTheOthersAlone() throws {
        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let directory = FileManager.default.temporaryDirectory
        let context = container.mainContext
        let registry = TransferEngineRegistry()
        registry.downloadRoots = [directory]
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
        // Background expiry must still reach the engines that are left.
        engines[1].enqueueDownload(
            remotePath: "/home/demo/notes/todo.md", to: directory.appendingPathComponent("\(UUID().uuidString).md")
        )
        XCTAssertEqual(engines[1].active.count, 1)
        registry.livenessGuard.cancelAllActive()
        XCTAssertTrue(engines[1].active.isEmpty)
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
