import AppIntents
import SwiftData

struct TermexServerEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Server")
    static let defaultQuery = TermexServerQuery()

    let id: UUID
    let name: String
    let host: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(host)"
        )
    }
}

struct TermexServerQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [TermexServerEntity] {
        let servers = try loadServers()
        let ids = Set(identifiers)
        return servers.filter { ids.contains($0.id) }
    }

    func suggestedEntities() async throws -> [TermexServerEntity] {
        try loadServers()
    }

    private func loadServers() throws -> [TermexServerEntity] {
        let container = try TermexModelContainerFactory.sharedContainer()
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<ServerProfile>(
            sortBy: [SortDescriptor(\.name)]
        )
        return try context.fetch(descriptor).map {
            TermexServerEntity(
                id: $0.id,
                name: $0.displayName,
                host: "\($0.username)@\($0.hostname):\($0.port)"
            )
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

struct TermexSnippetQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [TermexSnippetEntity] {
        let snippets = try loadSnippets()
        let ids = Set(identifiers)
        return snippets.filter { ids.contains($0.id) }
    }

    func suggestedEntities() async throws -> [TermexSnippetEntity] {
        try loadSnippets()
    }

    private func loadSnippets() throws -> [TermexSnippetEntity] {
        let container = try TermexModelContainerFactory.sharedContainer()
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<Snippet>(
            sortBy: [SortDescriptor(\.sortOrderValue), SortDescriptor(\.createdAt, order: .reverse)]
        )
        return try context.fetch(descriptor).map {
            TermexSnippetEntity(
                id: $0.id,
                name: $0.displayName,
                destinationName: nil
            )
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
