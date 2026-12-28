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
            let created = ServerProfile(
                id: demoServerID,
                name: demoServerName,
                hostname: DemoServer.hostname,
                port: 22,
                username: DemoServer.username,
                isFavorite: true
            )
            created.portForwards = [
                PortForwardConfig(
                    type: .local,
                    bindAddress: "127.0.0.1",
                    bindPort: 8080,
                    targetAddress: "localhost",
                    targetPort: 3000
                )
            ]
            context.insert(created)
            demoID = created.id
        }

        let stagingID: UUID
        if let stagingServer {
            stagingID = stagingServer.id
        } else {
            let created = ServerProfile(
                id: stagingServerID,
                name: stagingServerName,
                hostname: stagingHostname,
                port: 22,
                username: DemoServer.username,
                jumpHostID: demoID,
                usePersistentTmux: true
            )
            context.insert(created)
            stagingID = created.id
        }

        if !workplaces.contains(where: { $0.id == workplaceID })
            && !workplaces.contains(where: { $0.name == workplaceName && Set($0.serverIDs).isSubset(of: [demoID, stagingID]) }) {
            let workplace = Workplace(id: workplaceID, name: workplaceName)
            workplace.serverIDs = [demoID, stagingID]
            context.insert(workplace)
        }

        let hasLegacySeed = servers.contains { isSampleServer($0) && !sampleServerIDs.contains($0.id) }
        for (index, seed) in snippetSeeds.enumerated() {
            let present = snippets.contains { $0.id == seed.id }
                || (hasLegacySeed && snippets.contains { $0.name == seed.name && $0.command == seed.command })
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

    /// Removes the samples the user has not touched. Edited samples stay (the
    /// connect-time guard keeps them inert until the host is changed), and so
    /// does anything the user created. Saved routes that name a removed sample
    /// are dropped. A failure leaves its changes in `context`, so the app calls `purgeInIsolation`.
    @MainActor
    @discardableResult
    static func purgeUnmodified(
        in context: ModelContext,
        defaults: DefaultsAdapter = .live,
        beforeFetch: () throws -> Void = {},
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> PurgeResult {
        try beforeFetch()
        var result = PurgeResult()
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let workplaces = try context.fetch(FetchDescriptor<Workplace>())
        let snippets = try context.fetch(FetchDescriptor<Snippet>())

        var doomedServers = Set(servers.filter(isPristineSampleServer).map(\.id))
        // A kept profile may still jump through a sample; keep that one too.
        var changed = true
        while changed {
            changed = false
            for server in servers where !doomedServers.contains(server.id) {
                if let jump = server.jumpHostID, doomedServers.contains(jump) {
                    doomedServers.remove(jump)
                    changed = true
                }
            }
        }

        // Samples seeded before provenance existed have random ids. Their
        // snippets and workplace are only recognised when a legacy sample
        // server proves the earlier seed.
        let hasLegacySeed = servers.contains { isSampleServer($0) && !sampleServerIDs.contains($0.id) }
        let sampleIDs = Set(servers.filter(isSampleServer).map(\.id))
        let doomedWorkplaces = workplaces.filter {
            isPristineSampleWorkplace($0, sampleServerIDs: sampleIDs, allowLegacy: hasLegacySeed)
        }
        let doomedSnippets = snippets.filter { snippet in
            snippetSeeds.contains {
                $0.name == snippet.name && $0.command == snippet.command
                    && ($0.id == snippet.id || hasLegacySeed)
            }
        }

        for server in servers where doomedServers.contains(server.id) { context.delete(server) }
        for workplace in doomedWorkplaces { context.delete(workplace) }
        for snippet in doomedSnippets { context.delete(snippet) }
        // Kept workplaces must not point at deleted samples.
        let doomedWorkplaceIDs = Set(doomedWorkplaces.map(\.id))
        for workplace in workplaces where !doomedWorkplaceIDs.contains(workplace.id) {
            // Only the samples: a server that is missing here may still be on its way from iCloud.
            for serverID in doomedServers { workplace.removeServerID(serverID) }
        }

        try commit(context)

        result.removedServers = doomedServers.count

        dropRestoredRoutes(removedServerIDs: doomedServers, removedWorkplaceIDs: doomedWorkplaceIDs, defaults: defaults)
        return result
    }

    static func isSampleServer(_ server: ServerProfile) -> Bool {
        sampleServerIDs.contains(server.id) || isSampleHostname(server.hostname)
    }

    private static func isPristineSampleServer(_ server: ServerProfile) -> Bool {
        if server.id == demoServerID || server.hostname.lowercased() == DemoServer.hostname.lowercased() {
            return server.name == demoServerName
                && server.hostname.lowercased() == DemoServer.hostname.lowercased()
                && server.username == DemoServer.username
                && server.port == 22
                && hasNoUserCredentials(server)
        }
        if server.id == stagingServerID || server.hostname.lowercased() == stagingHostname {
            return server.name == stagingServerName
                && server.hostname.lowercased() == stagingHostname
                && server.username == DemoServer.username
                && server.port == 22
                && hasNoUserCredentials(server)
        }
        return false
    }

    private static func hasNoUserCredentials(_ server: ServerProfile) -> Bool {
        server.passwordKeychainID == nil
            && server.preferredKeyIDsData == nil
            && server.preferredCertificateIDsData == nil
            && server.startupCommand == nil
    }

    private static func isPristineSampleWorkplace(
        _ workplace: Workplace,
        sampleServerIDs: Set<UUID>,
        allowLegacy: Bool
    ) -> Bool {
        guard workplace.name == workplaceName,
              workplace.id == workplaceID || allowLegacy
        else { return false }
        // Anything the user added to it makes it theirs.
        return Set(workplace.serverIDs).isSubset(of: sampleServerIDs)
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
