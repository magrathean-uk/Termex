import AppIntents
import SwiftData
import SwiftUI

/// Siri and Shortcuts keep a copy of the names that they offer. This view asks for a new copy
/// whenever a server or a snippet is added, renamed or removed, or App Lock is switched on or off.
struct ShortcutParameterUpdater: View {
    @Query private var servers: [ServerProfile]
    @Query private var snippets: [Snippet]

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: offeredNames, initial: true) { _, _ in
                TermexShortcuts.updateAppShortcutParameters()
            }
    }

    private var offeredNames: OfferedShortcutNames {
        OfferedShortcutNames(
            servers: servers,
            snippets: snippets,
            hidesDetails: AppLockCoordinator.shared.isEnabled
        )
    }
}

/// What the system is told about the library. Sets, because the order does not matter.
struct OfferedShortcutNames: Equatable {
    private struct Entry: Hashable {
        let id: UUID
        let name: String
        let detail: String?
    }

    private let servers: Set<Entry>
    private let snippets: Set<Entry>

    init(servers: [ServerProfile], snippets: [Snippet], hidesDetails: Bool) {
        self.servers = Set(servers.map {
            let entity = TermexServerEntity($0, hidesDetails: hidesDetails)
            return Entry(id: entity.id, name: entity.name, detail: entity.host)
        })
        self.snippets = Set(snippets.map {
            let entity = TermexSnippetEntity($0, hidesDetails: hidesDetails)
            return Entry(id: entity.id, name: entity.name, detail: entity.destinationName)
        })
    }
}
