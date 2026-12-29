import AppIntents
import SwiftData

/// The saved records as Siri and Shortcuts see them. Sync can leave several rows with one identifier.
/// The first in this order counts everywhere, so what is offered is also what opens or runs. Copies can
/// share a name, so the order goes on until they differ in nothing that is shown or sent.
enum ShortcutRecords {
    static var serverOrder: [SortDescriptor<ServerProfile>] {
        [
            SortDescriptor(\.name), SortDescriptor(\.hostname), SortDescriptor(\.username), SortDescriptor(\.port)
        ]
    }

    static var snippetOrder: [SortDescriptor<Snippet>] {
        [
            SortDescriptor(\.sortOrderValue), SortDescriptor(\.createdAt, order: .reverse),
            SortDescriptor(\.name), SortDescriptor(\.command)
        ]
    }

    /// One entity for each identifier, in the order of the records. With `ids`, only for those.
    static func entities<Record: Identifiable, Entity>(
        from records: [Record],
        for ids: Set<UUID>? = nil,
        make: (Record) -> Entity
    ) -> [Entity] where Record.ID == UUID {
        var seen = Set<UUID>()
        return records.compactMap { record in
            if let ids, !ids.contains(record.id) { return nil }
            return seen.insert(record.id).inserted ? make(record) : nil
        }
    }
}

struct TermexServerEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Server")
    static let defaultQuery = TermexServerQuery()

    let id: UUID
    let name: String
    /// User, host and port, or nil while App Lock is on.
    let host: String?

    var displayRepresentation: DisplayRepresentation {
        if let host {
            return DisplayRepresentation(title: "\(name)", subtitle: "\(host)")
        }
        return DisplayRepresentation(title: "\(name)")
    }
}

extension TermexServerEntity {
    /// Shortcuts and Siri show entities without passing App Lock. With the lock on they carry the
    /// name only, and a server without one does not fall back to its host name.
    init(_ server: ServerProfile, hidesDetails: Bool) {
        self.init(
            id: server.id,
            name: hidesDetails && server.name.isEmpty ? "Unnamed Server" : server.displayName,
            host: hidesDetails ? nil : "\(server.username)@\(server.hostname):\(server.port)"
        )
    }
}

struct TermexServerQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [TermexServerEntity] {
        guard !identifiers.isEmpty else { return [] }
        return try await loadServers(for: Set(identifiers))
    }

    func suggestedEntities() async throws -> [TermexServerEntity] {
        try await loadServers()
    }

    private func loadServers(for ids: Set<UUID>? = nil) async throws -> [TermexServerEntity] {
        let hidesDetails = await AppLockCoordinator.shared.isEnabled
        let container = try TermexModelContainerFactory.sharedContainer()
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<ServerProfile>(sortBy: ShortcutRecords.serverOrder)
        return ShortcutRecords.entities(from: try context.fetch(descriptor), for: ids) {
            TermexServerEntity($0, hidesDetails: hidesDetails)
        }
    }
}

struct TermexSnippetEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Snippet")
    static let defaultQuery = TermexSnippetQuery()

    let id: UUID
    let name: String
    /// The command is deliberately not part of the entity's system-facing
    /// summary. It is kept off the entity altogether.
    let destinationName: String?

    var displayRepresentation: DisplayRepresentation {
        TermexSnippetEntity.representation(name: name, destinationName: destinationName)
    }

    static func representation(name: String, destinationName: String?) -> DisplayRepresentation {
        if let destinationName, !destinationName.isEmpty {
            return DisplayRepresentation(title: "\(name)", subtitle: "\(destinationName)")
        }
        return DisplayRepresentation(title: "\(name)")
    }
}

extension TermexSnippetEntity {
    /// A snippet without a name is listed by the start of its command, which stays behind App Lock.
    init(_ snippet: Snippet, hidesDetails: Bool) {
        self.init(
            id: snippet.id,
            name: hidesDetails && snippet.name.isEmpty ? "Unnamed Snippet" : snippet.displayName,
            destinationName: nil
        )
    }
}

struct TermexSnippetQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [TermexSnippetEntity] {
        guard !identifiers.isEmpty else { return [] }
        return try await loadSnippets(for: Set(identifiers))
    }

    func suggestedEntities() async throws -> [TermexSnippetEntity] {
        try await loadSnippets()
    }

    private func loadSnippets(for ids: Set<UUID>? = nil) async throws -> [TermexSnippetEntity] {
        let hidesDetails = await AppLockCoordinator.shared.isEnabled
        let container = try TermexModelContainerFactory.sharedContainer()
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<Snippet>(sortBy: ShortcutRecords.snippetOrder)
        return ShortcutRecords.entities(from: try context.fetch(descriptor), for: ids) {
            TermexSnippetEntity($0, hidesDetails: hidesDetails)
        }
    }
}

struct OpenTermexServerIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Termex Server"
    static let description = IntentDescription("Open a saved Termex server.")
    static let openAppWhenRun = true

    @Parameter(title: "Server")
    var server: TermexServerEntity

    func perform() async throws -> some IntentResult {
        TermexShortcutRequestStore.requestOpen(serverID: server.id)
        return .result()
    }
}

struct RunTermexSnippetIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Termex Snippet"
    static let description = IntentDescription("Open a saved server and run a saved snippet.")
    static let openAppWhenRun = true

    @Parameter(title: "Server")
    var server: TermexServerEntity

    @Parameter(title: "Snippet")
    var snippet: TermexSnippetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$snippet) on \(\.$server)")
    }

    func perform() async throws -> some IntentResult {
        TermexShortcutRequestStore.request(
            .runSnippet(serverID: server.id, snippetID: snippet.id)
        )
        return .result()
    }
}

struct TermexShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenTermexServerIntent(),
            phrases: [
                "Open \(\.$server) in \(.applicationName)",
                "Connect to \(\.$server) in \(.applicationName)"
            ],
            shortTitle: "Open Server",
            systemImageName: "terminal"
        )
        AppShortcut(
            intent: RunTermexSnippetIntent(),
            phrases: [
                "Run \(\.$snippet) in \(.applicationName)",
                "Send \(\.$snippet) in \(.applicationName)"
            ],
            shortTitle: "Run Snippet",
            systemImageName: "text.badge.plus"
        )
    }
}
