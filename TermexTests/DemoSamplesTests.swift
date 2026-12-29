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
        ModelContext(try makeContainer())
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self,
        ])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }

    /// Seeds, changes and saves in one context, then removes the samples twice, each time in a new one.
    /// The second time must not find anything more to remove.
    private func purgeAfterSaving(
        _ label: String = "",
        seeding: Bool = true,
        defaults: DefaultsAdapter? = nil,
        file: StaticString = #filePath,
        line: UInt = #line,
        change: (ModelContext) throws -> Void
    ) throws -> ModelContext {
        let container = try makeContainer()
        let first = ModelContext(container)
        if seeding { try DemoSamples.seed(in: first) }
        try change(first)
        try first.save()

        let defaults = defaults ?? Store().adapter
        try DemoSamples.purgeUnmodified(in: ModelContext(container), defaults: defaults)
        let kept = try contents(ModelContext(container))
        let again = try DemoSamples.purgeUnmodified(in: ModelContext(container), defaults: defaults)
        XCTAssertEqual(again.removedServers, 0, label, file: file, line: line)
        XCTAssertEqual(try contents(ModelContext(container)), kept, label, file: file, line: line)
        return ModelContext(container)
    }

    /// Every record with its id and name, and the members of the workspaces.
    private func contents(_ context: ModelContext) throws -> [String] {
        let servers = try servers(context).map { "server \($0.id) \($0.name)" }
        let snippets = try snippets(context).map { "snippet \($0.id) \($0.name)" }
        let workplaces = try workplaces(context).map { "workplace \($0.id) \($0.name) \($0.serverIDs)" }
        return (servers + snippets + workplaces).sorted()
    }

    private func server(_ id: UUID, in context: ModelContext) throws -> ServerProfile {
        try XCTUnwrap(servers(context).first { $0.id == id })
    }

    private func snippets(_ context: ModelContext) throws -> [Snippet] {
        try context.fetch(FetchDescriptor<Snippet>())
    }

    private func workplaces(_ context: ModelContext) throws -> [Workplace] {
        try context.fetch(FetchDescriptor<Workplace>())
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
        let legacy = ServerProfile(name: "Demo Server", hostname: "Demo.Termex.App", username: "demo")
        let legacyID = legacy.id
        context.insert(legacy)
        for _ in 1...2 {
            try DemoSamples.seed(in: context)

            let demoHosts = try servers(context).filter { $0.hostname.lowercased() == "demo.termex.app" }
            XCTAssertEqual(demoHosts.map(\.id), [legacyID])
            XCTAssertEqual(demoHosts.map(\.hostname), ["Demo.Termex.App"])
            // The other samples lead to the adopted server, not to the usual identifier.
            let staging = try XCTUnwrap(servers(context).first { $0.id == DemoSamples.stagingServerID })
            XCTAssertEqual(staging.jumpHostID, legacyID)
            let workplaces = try context.fetch(FetchDescriptor<Workplace>())
            XCTAssertEqual(workplaces.map(\.serverIDs), [[legacyID, DemoSamples.stagingServerID]])
            XCTAssertEqual(try servers(context).count, 2)
        }
    }

    // MARK: - Every seeded value counts

    func testUntouchedSamplesAreRemovedFromASavedStore() throws {
        let context = try purgeAfterSaving { _ in }
        XCTAssertEqual(try contents(context), [])
    }

    func testEachServerEditKeepsThatSample() throws {
        let edits: [(String, (ServerProfile) -> Void)] = [
            ("name", { $0.name = "Edited" }),
            ("hostname", { $0.hostname = "box.example.com" }),
            ("port", { $0.port = 2222 }),
            ("username", { $0.username = "me" }),
            ("password", { $0.passwordKeychainID = "made-up-id" }),
            ("login method", { $0.authMode = .key }),
            ("keys", { $0.preferredKeyIDs = ["made-up-key"] }),
            ("certificates", { $0.preferredCertificateIDs = [UUID()] }),
            ("identities only", { $0.identitiesOnly = true }),
            ("forwards", { $0.portForwards = [PortForwardConfig(bindPort: 9090, targetPort: 90)] }),
            ("unreadable forwards", { $0.portForwardsData = Data("?".utf8) }),
            ("jump host", { $0.jumpHostID = UUID() }),
            ("tmux", { $0.usePersistentTmux.toggle() }),
            ("tmux folder", { $0.tmuxWorkingDirectory = "/srv" }),
            ("startup command", { $0.startupCommand = "uptime" }),
            ("startup snippets", { $0.startupSnippetIDs = [UUID()] }),
            ("startup snippet commands", { $0.startupSnippetCommands = ["uptime"] }),
            ("environment", { $0.environmentVariables = [ServerEnvironmentVariable(key: "A", value: "1")] }),
            ("transport", { $0.connectionTransport = .eternalTerminal }),
            ("terminal type", { $0.terminalTypeOverride = "vt100" }),
            ("text encoding", { $0.textEncoding = .isoLatin1 }),
            ("mouse reporting", { $0.mouseReportingOverride = false }),
            ("option as meta", { $0.optionAsMetaOverride = false }),
            ("delete key", { $0.deleteSendsBackspaceOverride = true }),
            ("force line mode", { $0.forceLineModeOverride = true }),
            ("clipboard", { $0.allowClipboardWritingOverride = true }),
            ("close on disconnect", { $0.closeOnDisconnectOverride = true }),
            ("keepalive", { $0.keepAliveIntervalOverride = 30 }),
            ("SSHFP check", { $0.sshfpCheckOverride = true }),
            ("agent forwarding", { $0.agentForwardingOverride = true }),
            ("favourite", { $0.isFavorite.toggle() }),
        ]
        for id in [DemoSamples.demoServerID, DemoSamples.stagingServerID] {
            for (label, edit) in edits {
                let context = try purgeAfterSaving(label) { edit(try server(id, in: $0)) }
                XCTAssertTrue(try servers(context).contains { $0.id == id }, "\(label) of \(id)")
                XCTAssertEqual(try snippets(context).count, 0, label)
            }
        }
    }

    func testEachPartOfTheSeededForwardCounts() throws {
        let edits: [(String, (inout PortForwardConfig) -> Void)] = [
            ("type", { $0.type = .remote }),
            ("bind address", { $0.bindAddress = "::1" }),
            ("bind port", { $0.bindPort = 8081 }),
            ("target address", { $0.targetAddress = "db.example.com" }),
            ("target port", { $0.targetPort = 3001 }),
        ]
        for (label, edit) in edits {
            let context = try purgeAfterSaving(label) { context in
                let demo = try server(DemoSamples.demoServerID, in: context)
                edit(&demo.portForwards[0])
            }
            XCTAssertEqual(try servers(context).map(\.id), [DemoSamples.demoServerID], label)
        }
    }

    func testRemovedJumpHostKeepsStagingOnly() throws {
        let context = try purgeAfterSaving { context in
            try server(DemoSamples.stagingServerID, in: context).jumpHostID = nil
        }
        XCTAssertEqual(try servers(context).map(\.id), [DemoSamples.stagingServerID])
        XCTAssertTrue(DemoSamples.blocksLiveConnection(try server(DemoSamples.stagingServerID, in: context)))
    }

    func testEachSnippetEditKeepsThatSnippet() throws {
        let seed = DemoSamples.snippetSeeds[1]
        let edits: [(String, (Snippet) -> Void)] = [
            ("name", { $0.name = "Edited" }),
            ("command", { $0.command = "df" }),
            ("insert mode", { $0.insertMode = .insert }),
            ("send mode", { $0.sendMode = .controlM }),
            ("order", { $0.sortOrder = 7 }),
        ]
        for (label, edit) in edits {
            let context = try purgeAfterSaving(label) { context in
                edit(try XCTUnwrap(snippets(context).first { $0.id == seed.id }))
            }
            XCTAssertEqual(try snippets(context).map(\.id), [seed.id], label)
            XCTAssertEqual(try servers(context).count, 0, label)
        }
    }

    func testEachWorkspaceEditKeepsItsMembers() throws {
        let demo = DemoSamples.demoServerID
        let staging = DemoSamples.stagingServerID
        let missing = UUID()
        let edits: [(String, String, [UUID])] = [
            ("name", "Edited", [demo, staging]),
            ("order", DemoSamples.workplaceName, [staging, demo]),
            ("removed member", DemoSamples.workplaceName, [demo]),
            ("no member", DemoSamples.workplaceName, []),
            ("member that is not here", DemoSamples.workplaceName, [demo, staging, missing]),
        ]
        for (label, name, members) in edits {
            let context = try purgeAfterSaving(label) { context in
                let workplace = try XCTUnwrap(workplaces(context).first)
                workplace.name = name
                workplace.serverIDs = members
            }
            XCTAssertEqual(try workplaces(context).map(\.name), [name], label)
            XCTAssertEqual(try workplaces(context).map(\.serverIDs), [members], label)
            XCTAssertEqual(
                Set(try servers(context).map(\.id)), Set(members).subtracting([missing]), label
            )
        }
    }

    // MARK: - Dependencies, copies and earlier samples

    func testSnippetThatAKeptServerStartsWithIsKept() throws {
        let used = DemoSamples.snippetSeeds[1].id
        let context = try purgeAfterSaving { context in
            let mine = ServerProfile(name: "Mine", hostname: "box.example.com", username: "me")
            mine.startupSnippetIDs = [used]
            context.insert(mine)
        }
        XCTAssertEqual(try snippets(context).map(\.id), [used])
    }

    func testChangedCopyWithTheSameIDIsKeptWithItsReferences() throws {
        let store = Store()
        let demo = DemoSamples.demoServerID
        let seed = DemoSamples.snippetSeeds[0]
        RootRoutePersistence.save(.server(demo), defaults: store.adapter)
        let context = try purgeAfterSaving(defaults: store.adapter) { context in
            context.insert(ServerProfile(id: demo, name: "Changed copy", hostname: "demo.termex.app", username: "demo"))
            context.insert(Snippet(id: seed.id, name: "Changed copy", command: seed.command))
            let mine = Workplace(name: "Mine")
            mine.serverIDs = [demo, DemoSamples.stagingServerID]
            context.insert(mine)
        }
        XCTAssertEqual(try servers(context).map(\.name), ["Changed copy"])
        XCTAssertEqual(try snippets(context).map(\.name), ["Changed copy"])
        XCTAssertEqual(try workplaces(context).map(\.serverIDs), [[demo]])
        XCTAssertEqual(RootRoutePersistence.load(defaults: store.adapter).id, demo)
    }

    /// Writes what Termex seeded before the samples had fixed ids.
    private func insertLegacySamples(in context: ModelContext) -> (demo: ServerProfile, staging: ServerProfile, workplace: Workplace) {
        let demo = ServerProfile(name: "Demo Server", hostname: "demo.termex.app", username: "demo", isFavorite: true)
        demo.portForwards = [PortForwardConfig(bindPort: 8080, targetAddress: "localhost", targetPort: 3000)]
        let staging = ServerProfile(
            name: "Staging (via Demo Server)", hostname: "staging.demo.termex.app", username: "demo",
            jumpHostID: demo.id, usePersistentTmux: true
        )
        let workplace = Workplace(name: "Demo Workspace")
        workplace.serverIDs = [demo.id, staging.id]
        context.insert(demo)
        context.insert(staging)
        context.insert(workplace)
        for (index, seed) in DemoSamples.snippetSeeds.enumerated() {
            context.insert(Snippet(name: seed.name, command: seed.command, sortOrder: index))
        }
        return (demo, staging, workplace)
    }

    func testEarlierSamplesAreRemovedExceptSnippetsThatNothingIdentifies() throws {
        let context = try purgeAfterSaving(seeding: false) { _ = insertLegacySamples(in: $0) }
        XCTAssertEqual(try servers(context).count, 0)
        XCTAssertEqual(try workplaces(context).count, 0)
        XCTAssertEqual(try snippets(context).count, DemoSamples.snippetSeeds.count)
    }

    func testKeptEarlierSnippetsAreNotSeededASecondTime() throws {
        let context = try purgeAfterSaving(seeding: false) { _ = insertLegacySamples(in: $0) }
        let kept = Set(try snippets(context).map(\.id))
        try DemoSamples.seed(in: context)
        XCTAssertEqual(try servers(context).count, 2)
        XCTAssertEqual(Set(try snippets(context).map(\.id)), kept)
    }

    func testEditedEarlierWorkspaceKeepsItsServers() throws {
        var members: [UUID] = []
        let context = try purgeAfterSaving(seeding: false) { context in
            let samples = insertLegacySamples(in: context)
            members = [samples.staging.id, samples.demo.id]
            samples.workplace.name = "Edited"
            samples.workplace.serverIDs = members
        }
        XCTAssertEqual(try workplaces(context).map(\.serverIDs), [members])
        XCTAssertEqual(Set(try servers(context).map(\.id)), Set(members))
    }

    func testRecordsThatOnlyLookLikeEarlierSamplesAreKept() throws {
        let context = try purgeAfterSaving(seeding: false) { context in
            let mine = ServerProfile(name: "Demo Server", hostname: "demo.termex.app", username: "demo")
            context.insert(mine)
            let workplace = Workplace(name: "Demo Workspace")
            workplace.serverIDs = [mine.id]
            context.insert(workplace)
            context.insert(Snippet(name: "Disk usage", command: "df -h", sortOrder: 1))
        }
        XCTAssertEqual(try contents(context).count, 3)
        XCTAssertTrue(DemoSamples.blocksLiveConnection(try XCTUnwrap(servers(context).first)))
    }

    func testSampleHostnameMatchIsCaseInsensitiveAndIncludesSubdomains() {
        XCTAssertTrue(DemoSamples.isSampleHostname("DEMO.termex.app"))
        XCTAssertTrue(DemoSamples.isSampleHostname("staging.demo.termex.app "))
        XCTAssertFalse(DemoSamples.isSampleHostname("notdemo.termex.app"))
        XCTAssertFalse(DemoSamples.isSampleHostname("example.com"))
    }
}
