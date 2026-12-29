import Foundation
import SwiftData

/// Provenance for the objects demo mode seeds. Samples carry fixed ids, so
/// seeding is idempotent and exit can tell them from user-created records.
enum DemoSamples {
    static let demoServerID = UUID(uuidString: "D3A10000-0000-4000-8000-000000000001")!
    static let stagingServerID = UUID(uuidString: "D3A10000-0000-4000-8000-000000000002")!
    static let workplaceID = UUID(uuidString: "D3A10000-0000-4000-8000-000000000003")!

    static let demoServerName = "Demo Server"
    static let stagingServerName = "Staging (via Demo Server)"
    static let stagingHostname = "staging.demo.termex.app"
    static let workplaceName = "Demo Workspace"

    struct SnippetSeed {
        let id: UUID
        let name: String
        let command: String
    }

    static let snippetSeeds: [SnippetSeed] = [
        ("System info", "uname -a && uptime"),
        ("Disk usage", "df -h"),
        ("Tail app log", "tail -n 20 logs/app.log"),
        ("Deploy", "./scripts/deploy.sh {{target}}"),
    ].enumerated().map { index, item in
        SnippetSeed(
            id: UUID(uuidString: String(format: "D3A10000-0000-4000-8000-0000000001%02d", index))!,
            name: item.0,
            command: item.1
        )
    }

    static let sampleServerIDs: Set<UUID> = [demoServerID, stagingServerID]

    /// True for the simulated destinations, whatever the profile is called.
    static func isSampleHostname(_ hostname: String) -> Bool {
        let host = hostname.trimmingCharacters(in: .whitespaces).lowercased()
        let root = DemoServer.hostname.lowercased()
        return host == root || host.hasSuffix("." + root)
    }

    /// A profile that is still pointed at a simulated destination must never
    /// be dialled live. Editing the host is the explicit act that lifts this.
    static func blocksLiveConnection(_ server: ServerProfile) -> Bool {
        isSampleHostname(server.hostname)
    }

    static let liveConnectionBlockedMessage =
        "This is a sample profile from Demo Mode and points at a simulated destination. Edit its host and credentials to connect to a real server."

    // MARK: Seed values

    /// The samples as they are seeded. Exit compares with these, so a new seed value is compared as well.
    private static func makeDemoServer() -> ServerProfile {
        let server = ServerProfile(
            id: demoServerID,
            name: demoServerName,
            hostname: DemoServer.hostname,
            port: 22,
            username: DemoServer.username,
            isFavorite: true
        )
        server.portForwards = [
            PortForwardConfig(
                type: .local,
                bindAddress: "127.0.0.1",
                bindPort: 8080,
                targetAddress: "localhost",
                targetPort: 3000
            )
        ]
        return server
    }

    private static func makeStagingServer(jumpHostID: UUID?) -> ServerProfile {
        ServerProfile(
            id: stagingServerID,
            name: stagingServerName,
            hostname: stagingHostname,
            port: 22,
            username: DemoServer.username,
            jumpHostID: jumpHostID,
            usePersistentTmux: true
        )
    }

    // MARK: Seeding

    struct StoreIsSyncing: LocalizedError {
        var errorDescription: String? { "The samples wait for the next launch, which opens the store without iCloud." }
    }

    /// Inserts any sample that is missing. Safe to call repeatedly. Refuses while the store syncs,
    /// because the samples would appear on the user's other devices.
    @MainActor
    static func seed(
        in context: ModelContext,
        isSyncing: Bool = TermexModelContainerFactory.launchSyncMode == .appleCloud
    ) throws {
        guard !isSyncing else { throw StoreIsSyncing() }
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let workplaces = try context.fetch(FetchDescriptor<Workplace>())
        let snippets = try context.fetch(FetchDescriptor<Snippet>())

        // Samples seeded before provenance existed carry random ids; adopt them
        // instead of adding a second copy.
        let demoServer = servers.first { $0.id == demoServerID }
            ?? servers.first { $0.hostname.lowercased() == DemoServer.hostname.lowercased() }
        let stagingServer = servers.first { $0.id == stagingServerID }
            ?? servers.first { $0.hostname.lowercased() == stagingHostname }

        let demoID: UUID
        if let demoServer {
            demoID = demoServer.id
        } else {
            let created = makeDemoServer()
            context.insert(created)
            demoID = created.id
        }

        let stagingID: UUID
        if let stagingServer {
            stagingID = stagingServer.id
        } else {
            let created = makeStagingServer(jumpHostID: demoID)
            context.insert(created)
            stagingID = created.id
        }

        if !workplaces.contains(where: { $0.id == workplaceID })
            && !workplaces.contains(where: { $0.name == workplaceName && Set($0.serverIDs).isSubset(of: [demoID, stagingID]) }) {
            let workplace = Workplace(id: workplaceID, name: workplaceName)
            workplace.serverIDs = [demoID, stagingID]
            context.insert(workplace)
        }

        for (index, seed) in snippetSeeds.enumerated() {
            // Exit keeps snippets from before provenance existed; the same one is not shown twice.
            let present = snippets.contains {
                $0.id == seed.id || ($0.name == seed.name && $0.command == seed.command)
            }
            if !present {
                context.insert(Snippet(id: seed.id, name: seed.name, command: seed.command, sortOrder: index))
            }
        }

        try context.save()
    }

    // MARK: Exit

    struct PurgeResult: Equatable {
        var removedServers = 0
    }

    /// Removes the untouched samples from the store behind `visible`, the context that the screens use.
    /// The removal has its own context, so when it fails, `visible` holds nothing of it that a later
    /// save could write, and the same call can be made again.
    @MainActor
    @discardableResult
    static func purgeInIsolation(
        behind visible: ModelContext,
        defaults: DefaultsAdapter = .live,
        beforeFetch: () throws -> Void = {},
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> PurgeResult {
        // The other context reads only what is saved, and an edit that still waits can be what keeps a sample.
        if visible.hasChanges { try visible.save() }
        let context = ModelContext(visible.container)
        context.autosaveEnabled = false
        return try purgeUnmodified(in: context, defaults: defaults, beforeFetch: beforeFetch, commit: commit)
    }

    static func exitFailedMessage(for error: any Error) -> String {
        "The samples could not be removed: \(error.localizedDescription)\n\nNothing was deleted. The samples are still here, and Demo Mode stays on so that they cannot connect to a real server. To try again, tap Exit Demo Mode."
    }

    /// Removes the samples that still have every value they were seeded with. Edited samples stay (the
    /// connect-time guard keeps them inert until the host is changed), with the samples they need, and
    /// so does anything the user created. Saved routes that name a removed sample are dropped.
    @MainActor
    @discardableResult
    static func purgeUnmodified(
        in context: ModelContext,
        defaults: DefaultsAdapter = .live,
        beforeFetch: () throws -> Void = {},
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> PurgeResult {
        try beforeFetch()
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let workplaces = try context.fetch(FetchDescriptor<Workplace>())
        let snippets = try context.fetch(FetchDescriptor<Snippet>())

        // Samples seeded before provenance existed have random ids. A server still names a simulated
        // destination, and a workplace such servers. A snippet names nothing, so without its id it stays.
        let legacyDemoIDs = Set(servers.filter { !sampleServerIDs.contains($0.id) && isPristineDemoServer($0) }.map(\.id))
        let demoIDs = legacyDemoIDs.union([demoServerID])
        let legacyStagingIDs = Set(servers.filter {
            !sampleServerIDs.contains($0.id) && isPristineStagingServer($0, demoIDs: demoIDs)
        }.map(\.id))
        let stagingIDs = legacyStagingIDs.union([stagingServerID])

        let doomedWorkplaces = workplaces.filter { workplace in
            guard workplace.name == workplaceName else { return false }
            let isSeeded = workplace.id == workplaceID
            return hasMembers(
                workplace,
                demoIDs: isSeeded ? demoIDs : legacyDemoIDs,
                stagingIDs: isSeeded ? stagingIDs : legacyStagingIDs
            )
        }
        let doomedWorkplaceRecords = Set(doomedWorkplaces.map(\.persistentModelID))
        let keptWorkplaces = workplaces.filter { !doomedWorkplaceRecords.contains($0.persistentModelID) }

        // Records are chosen one by one: another copy with the same id may have been edited.
        var doomedServers = servers.filter { server in
            switch server.id {
            case demoServerID: isPristineDemoServer(server)
            case stagingServerID: isPristineStagingServer(server, demoIDs: demoIDs)
            default: isPristineDemoServer(server) || isPristineStagingServer(server, demoIDs: demoIDs)
            }
        }
        // An edited sample workspace keeps its servers, because its members and their order may be the edit.
        // An earlier one has no id that tells it from the user's own, so any workspace keeps earlier samples.
        let legacyIDs = legacyDemoIDs.union(legacyStagingIDs)
        var neededIDs = Set(keptWorkplaces.flatMap { workplace in
            workplace.serverIDs.filter { workplace.id == workplaceID || legacyIDs.contains($0) }
        })
        // A kept profile may still jump through a sample; keep that one too.
        var keptServers: [ServerProfile] = []
        while true {
            doomedServers.removeAll { neededIDs.contains($0.id) }
            let doomedRecords = Set(doomedServers.map(\.persistentModelID))
            keptServers = servers.filter { !doomedRecords.contains($0.persistentModelID) }
            let jumpIDs = Set(keptServers.compactMap(\.jumpHostID))
            if jumpIDs.isSubset(of: neededIDs) { break }
            neededIDs.formUnion(jumpIDs)
        }

        let startupSnippetIDs = Set(keptServers.flatMap(\.startupSnippetIDs))
        let doomedSnippets = snippets.filter { isPristineSnippet($0) && !startupSnippetIDs.contains($0.id) }

        // An id that a kept copy still has remains valid in workplaces and routes.
        let removedServerIDs = Set(doomedServers.map(\.id)).subtracting(keptServers.map(\.id))
        let removedWorkplaceIDs = Set(doomedWorkplaces.map(\.id)).subtracting(keptWorkplaces.map(\.id))
        let result = PurgeResult(removedServers: doomedServers.count)

        for server in doomedServers { context.delete(server) }
        for workplace in doomedWorkplaces { context.delete(workplace) }
        for snippet in doomedSnippets { context.delete(snippet) }
        // Kept workplaces must not point at deleted samples.
        for workplace in keptWorkplaces {
            // Only the samples: a server that is missing here may still be on its way from iCloud.
            for serverID in removedServerIDs { workplace.removeServerID(serverID) }
        }

        try commit(context)

        dropRestoredRoutes(
            removedServerIDs: removedServerIDs,
            removedWorkplaceIDs: removedWorkplaceIDs,
            defaults: defaults
        )
        return result
    }

    private static func isPristineDemoServer(_ server: ServerProfile) -> Bool {
        hasSameValues(server, makeDemoServer())
    }

    private static func isPristineStagingServer(_ server: ServerProfile, demoIDs: Set<UUID>) -> Bool {
        guard let jumpHostID = server.jumpHostID, demoIDs.contains(jumpHostID) else { return false }
        return hasSameValues(server, makeStagingServer(jumpHostID: jumpHostID))
    }

    /// Compares every stored value except the id. Raw values are compared, so one that this version
    /// cannot read counts as an edit. Add new `ServerProfile` fields here.
    private static func hasSameValues(_ server: ServerProfile, _ seed: ServerProfile) -> Bool {
        let sameEndpoint = server.name == seed.name
            && server.hostname == seed.hostname
            && server.port == seed.port
            && server.username == seed.username
            && server.jumpHostID == seed.jumpHostID
            && server.connectionTransportRaw == seed.connectionTransportRaw
            && server.isFavorite == seed.isFavorite
        let sameLogin = server.passwordKeychainID == seed.passwordKeychainID
            && server.authModeRaw == seed.authModeRaw
            && server.preferredKeyIDsData == seed.preferredKeyIDsData
            && server.preferredCertificateIDsData == seed.preferredCertificateIDsData
            && server.identitiesOnly == seed.identitiesOnly
            && server.sshfpCheckOverride == seed.sshfpCheckOverride
            && server.agentForwardingOverride == seed.agentForwardingOverride
        let sameSession = server.usePersistentTmux == seed.usePersistentTmux
            && server.tmuxWorkingDirectory == seed.tmuxWorkingDirectory
            && server.startupCommand == seed.startupCommand
            && server.startupSnippetIDsData == seed.startupSnippetIDsData
            && server.startupSnippetCommandsData == seed.startupSnippetCommandsData
            && server.environmentVariablesData == seed.environmentVariablesData
            && server.closeOnDisconnectOverride == seed.closeOnDisconnectOverride
            && server.keepAliveIntervalOverride == seed.keepAliveIntervalOverride
        let sameTerminal = server.terminalTypeOverride == seed.terminalTypeOverride
            && server.textEncodingRaw == seed.textEncodingRaw
            && server.mouseReportingOverride == seed.mouseReportingOverride
            && server.optionAsMetaOverride == seed.optionAsMetaOverride
            && server.deleteSendsBackspaceOverride == seed.deleteSendsBackspaceOverride
            && server.forceLineModeOverride == seed.forceLineModeOverride
            && server.allowClipboardWritingOverride == seed.allowClipboardWritingOverride
        // Every seeded forward gets a new id, so only the rest of it can be compared.
        let sameForwards = (server.portForwardsData == nil) == (seed.portForwardsData == nil)
            && server.portForwards.elementsEqual(seed.portForwards) { forward, seeded in
                var forward = forward
                forward.id = seeded.id
                return forward == seeded
            }
        return sameEndpoint && sameLogin && sameSession && sameTerminal && sameForwards
    }

    /// The two samples in the seeded order and nothing else.
    private static func hasMembers(_ workplace: Workplace, demoIDs: Set<UUID>, stagingIDs: Set<UUID>) -> Bool {
        let members = workplace.serverIDs
        return members.count == 2 && demoIDs.contains(members[0]) && stagingIDs.contains(members[1])
    }

    private static func isPristineSnippet(_ snippet: Snippet) -> Bool {
        guard let index = snippetSeeds.firstIndex(where: { $0.id == snippet.id }) else { return false }
        let seed = snippetSeeds[index]
        return snippet.name == seed.name
            && snippet.command == seed.command
            && snippet.sortOrderValue == index
            && snippet.insertModeRaw == SnippetInsertMode.send.rawValue
            && snippet.sendModeRaw == SnippetSendMode.enter.rawValue
    }

    private static func dropRestoredRoutes(
        removedServerIDs: Set<UUID>,
        removedWorkplaceIDs: Set<UUID>,
        defaults: DefaultsAdapter
    ) {
        let route = RootRoutePersistence.load(defaults: defaults)
        switch route.kind {
        case .none:
            break
        case .server:
            if let id = route.id, removedServerIDs.contains(id) { RootRoutePersistence.clear(defaults: defaults) }
        case .workplace:
            if let id = route.id, removedWorkplaceIDs.contains(id) {
                RootRoutePersistence.clear(defaults: defaults)
            }
        case .workspace:
            let remaining = route.serverIDs.filter { !removedServerIDs.contains($0) }
            if remaining.isEmpty {
                RootRoutePersistence.clear(defaults: defaults)
            } else if remaining.count != route.serverIDs.count {
                RootRoutePersistence.save(.workspace(remaining), defaults: defaults)
            }
        }
        let recentKey = "recentWorkspaceServerIDs"
        if let raw = defaults.string(recentKey), !raw.isEmpty {
            let kept = raw.split(separator: ",").filter { part in
                guard let id = UUID(uuidString: String(part)) else { return false }
                return !removedServerIDs.contains(id)
            }
            if kept.isEmpty { defaults.remove(recentKey) } else { defaults.setString(kept.joined(separator: ","), recentKey) }
        }
    }
}
