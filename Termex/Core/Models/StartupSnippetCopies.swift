import Foundation
import SwiftData

/// Servers store the text of their startup snippets, and a connection runs that copy. A change to a
/// snippet therefore has to reach every server that uses it, or the old command keeps running.
enum StartupSnippetCopies {
    /// Call this before the snippet itself changes and save both together.
    /// - Parameter command: the new command, or nil when the snippet is deleted.
    static func update(for snippet: Snippet, to command: String?, in context: ModelContext) throws {
        let id = snippet.id
        let servers = try context.fetch(FetchDescriptor<ServerProfile>()).filter { $0.startupSnippetIDs.contains(id) }
        guard !servers.isEmpty else { return }

        let local = try context.fetch(FetchDescriptor<Snippet>())
            .sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.createdAt < $1.createdAt
            }
            .map { (id: $0.id, command: $0.command) }

        for server in servers {
            let selection = StartupSnippetSelection(
                storedIDs: Set(server.startupSnippetIDs),
                storedCommands: server.startupSnippetCommands,
                local: local
            )
            let commands = selection.commands(changing: id, to: command)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if commands != server.startupSnippetCommands {
                server.startupSnippetCommands = commands
            }
            if command == nil {
                server.startupSnippetIDs.removeAll { $0 == id }
            }
        }
    }
}
