import SwiftData
import XCTest
@testable import Termex

@MainActor
final class DemoSamplesTests: XCTestCase {
    private final class Store: @unchecked Sendable {
        var strings: [String: String] = [:]
        var adapter: DefaultsAdapter {
            var adapter = DefaultsAdapter.live
            adapter.string = { [self] key in strings[key] }
            adapter.setString = { [self] value, key in strings[key] = value }
            adapter.remove = { [self] key in strings.removeValue(forKey: key) }
            return adapter
        }
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        return ModelContext(container)
    }

    private func servers(_ context: ModelContext) throws -> [ServerProfile] {
        try context.fetch(FetchDescriptor<ServerProfile>())
    }

    func testSeedingIsIdempotent() throws {
        let context = try makeContext()
        try DemoSamples.seed(in: context)
        try DemoSamples.seed(in: context)
        XCTAssertEqual(try servers(context).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Workplace>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Snippet>()).count, DemoSamples.snippetSeeds.count)
    }

    func testPurgeKeepsUserItemsAndRemovesUntouchedSamples() throws {
        let context = try makeContext()
        let mine = ServerProfile(name: "Mine", hostname: "box.example.com", username: "me")
        context.insert(mine)
        context.insert(Snippet(name: "Mine", command: "ls"))
        context.insert(Workplace(name: "Mine"))
        try DemoSamples.seed(in: context)

        let store = Store()
        let result = try DemoSamples.purgeUnmodified(in: context, defaults: store.adapter)

        XCTAssertEqual(result.removedServers, 2)
        XCTAssertEqual(try servers(context).map(\.id), [mine.id])
        XCTAssertEqual(try context.fetch(FetchDescriptor<Snippet>()).map(\.name), ["Mine"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<Workplace>()).map(\.name), ["Mine"])
    }

    func testSamplesAreNotAddedToAStoreThatSyncs() throws {
        let context = try makeContext()
        XCTAssertThrowsError(try DemoSamples.seed(in: context, isSyncing: true))
        XCTAssertTrue(try servers(context).isEmpty)
    }

    func testPurgeKeepsWorkplaceEntriesWhoseServersAreNotHereYet() throws {
        let context = try makeContext()
        let notDelivered = UUID()
        let workplace = Workplace(name: "Mine")
        workplace.serverIDs = [notDelivered, DemoSamples.demoServerID]
        context.insert(workplace)
        try DemoSamples.seed(in: context)

        try DemoSamples.purgeUnmodified(in: context, defaults: Store().adapter)

        XCTAssertEqual(workplace.serverIDs, [notDelivered])
    }

    func testEditedSampleSurvivesButStaysBlockedUntilHostChanges() throws {
        let context = try makeContext()
        try DemoSamples.seed(in: context)
        let demo = try XCTUnwrap(servers(context).first { $0.id == DemoSamples.demoServerID })
        demo.name = "My renamed sample"
        let staging = try XCTUnwrap(servers(context).first { $0.id == DemoSamples.stagingServerID })

        try DemoSamples.purgeUnmodified(in: context, defaults: Store().adapter)

        let remaining = try servers(context)
        XCTAssertTrue(remaining.contains { $0.id == DemoSamples.demoServerID })
        XCTAssertFalse(remaining.contains { $0.id == staging.id })
        XCTAssertTrue(DemoSamples.blocksLiveConnection(demo))
        demo.hostname = "real.example.com"
        XCTAssertFalse(DemoSamples.blocksLiveConnection(demo))
    }

    func testJumpHostOfKeptSampleIsKept() throws {
        let context = try makeContext()
        try DemoSamples.seed(in: context)
        let staging = try XCTUnwrap(servers(context).first { $0.id == DemoSamples.stagingServerID })
        staging.name = "Edited"

        try DemoSamples.purgeUnmodified(in: context, defaults: Store().adapter)

        XCTAssertEqual(Set(try servers(context).map(\.id)), DemoSamples.sampleServerIDs)
    }

    func testRestoredRoutesToRemovedSamplesAreDropped() throws {
        let context = try makeContext()
        let mine = ServerProfile(name: "Mine", hostname: "box.example.com", username: "me")
        context.insert(mine)
        try DemoSamples.seed(in: context)
        let store = Store()
        let adapter = store.adapter
        RootRoutePersistence.save(.workspace([DemoSamples.demoServerID, mine.id]), defaults: adapter)
        store.strings["recentWorkspaceServerIDs"] = "\(DemoSamples.demoServerID.uuidString),\(mine.id.uuidString)"

        try DemoSamples.purgeUnmodified(in: context, defaults: adapter)

        XCTAssertEqual(RootRoutePersistence.load(defaults: adapter).serverIDs, [mine.id])
        XCTAssertEqual(store.strings["recentWorkspaceServerIDs"], mine.id.uuidString)

        RootRoutePersistence.save(.server(DemoSamples.stagingServerID), defaults: adapter)
        try DemoSamples.seed(in: context)
        try DemoSamples.purgeUnmodified(in: context, defaults: adapter)
        XCTAssertEqual(RootRoutePersistence.load(defaults: adapter).kind, .none)
    }

    private enum FixtureError: Error { case injected }

    /// Fails one exit, saves something else from the visible context, and opens the store again before the retry.
    private func checkFailedExitThenRetry(failFetch: Bool) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-demo-exit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        func open() throws -> ModelContext {
            ModelContext(try TermexModelContainerFactory.makeContainer(syncMode: .localOnly, directory: directory))
        }
        func members(_ context: ModelContext) throws -> [UUID]? {
            try context.fetch(FetchDescriptor<Workplace>()).first { $0.name == "Mine" }?.serverIDs
        }

        let mineID = UUID()
        let store = Store()
        RootRoutePersistence.save(.workspace([DemoSamples.demoServerID, mineID]), defaults: store.adapter)
        store.strings["recentWorkspaceServerIDs"] = "\(DemoSamples.demoServerID.uuidString),\(mineID.uuidString)"
        let routes = store.strings

        do {
            let visible = try open()
            let mine = ServerProfile(id: mineID, name: "Mine", hostname: "box.example.com", username: "me")
            visible.insert(mine)
            let workplace = Workplace(name: "Mine")
            workplace.serverIDs = [mineID, DemoSamples.demoServerID]
            visible.insert(workplace)
            try DemoSamples.seed(in: visible)
            mine.name = "Renamed"

            XCTAssertThrowsError(try DemoSamples.purgeInIsolation(
                behind: visible,
                defaults: store.adapter,
                beforeFetch: { if failFetch { throw FixtureError.injected } },
                commit: { _ in throw FixtureError.injected }
            ))

            XCTAssertFalse(visible.hasChanges, "a later save must have nothing of the removal to write")
            XCTAssertEqual(Set(try servers(visible).map(\.id)), DemoSamples.sampleServerIDs.union([mineID]))
            XCTAssertEqual(workplace.serverIDs, [mineID, DemoSamples.demoServerID])
            visible.insert(Snippet(name: "Unrelated", command: "ls"))
            try visible.save()
        }

        let reopened = try open()
        XCTAssertEqual(Set(try servers(reopened).map(\.id)), DemoSamples.sampleServerIDs.union([mineID]))
        XCTAssertEqual(try servers(reopened).first { $0.id == mineID }?.name, "Renamed")
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Workplace>()), 2)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Snippet>()), DemoSamples.snippetSeeds.count + 1)
        XCTAssertEqual(try members(reopened), [mineID, DemoSamples.demoServerID])
        XCTAssertEqual(store.strings, routes)

        XCTAssertEqual(
            try DemoSamples.purgeInIsolation(behind: reopened, defaults: store.adapter).removedServers, 2
        )

        let cleaned = try open()
        XCTAssertEqual(try servers(cleaned).map(\.id), [mineID])
        XCTAssertEqual(try cleaned.fetch(FetchDescriptor<Workplace>()).map(\.name), ["Mine"])
        XCTAssertEqual(try cleaned.fetch(FetchDescriptor<Snippet>()).map(\.name), ["Unrelated"])
        XCTAssertEqual(try members(cleaned), [mineID])
        XCTAssertEqual(RootRoutePersistence.load(defaults: store.adapter).serverIDs, [mineID])
        XCTAssertEqual(store.strings["recentWorkspaceServerIDs"], mineID.uuidString)
    }

    func testFailedFetchLeavesNothingForALaterSaveAndCanBeRetried() throws {
        try checkFailedExitThenRetry(failFetch: true)
    }

    func testFailedSaveLeavesNothingForALaterSaveAndCanBeRetried() throws {
        try checkFailedExitThenRetry(failFetch: false)
    }

    func testAnEditThatIsNotSavedYetKeepsItsSample() throws {
        let context = try makeContext()
        context.autosaveEnabled = false
        try DemoSamples.seed(in: context)
        let staging = try XCTUnwrap(servers(context).first { $0.id == DemoSamples.stagingServerID })
        staging.name = "Edited"

        try DemoSamples.purgeInIsolation(behind: context, defaults: Store().adapter)

        let saved = try servers(ModelContext(context.container))
        XCTAssertEqual(Set(saved.map(\.id)), DemoSamples.sampleServerIDs)
        XCTAssertTrue(saved.contains { $0.name == "Edited" })
    }

    func testLegacyRandomIDSamplesAreAdoptedNotDuplicated() throws {
        let context = try makeContext()
        context.insert(ServerProfile(name: "Demo Server", hostname: "Demo.Termex.App", username: "demo"))
        try DemoSamples.seed(in: context)
        let demoHosts = try servers(context).filter { $0.hostname.lowercased() == "demo.termex.app" }
        XCTAssertEqual(demoHosts.count, 1)
    }

    func testSampleHostnameMatchIsCaseInsensitiveAndIncludesSubdomains() {
        XCTAssertTrue(DemoSamples.isSampleHostname("DEMO.termex.app"))
        XCTAssertTrue(DemoSamples.isSampleHostname("staging.demo.termex.app "))
        XCTAssertFalse(DemoSamples.isSampleHostname("notdemo.termex.app"))
        XCTAssertFalse(DemoSamples.isSampleHostname("example.com"))
    }
}
