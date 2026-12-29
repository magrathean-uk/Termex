import AppIntents
import SwiftData
import SwiftUI

/// Siri and Shortcuts keep a copy of the names that they offer. This view asks for a new copy
/// whenever a server or a snippet is added, renamed or removed, or App Lock is switched on or off.
struct ShortcutParameterUpdater: View {
    @Query(sort: ShortcutRecords.serverOrder) private var servers: [ServerProfile]
    @Query(sort: ShortcutRecords.snippetOrder) private var snippets: [Snippet]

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

    /// The records come in the order of `ShortcutRecords`, because the first of two copies counts.
    init(servers: [ServerProfile], snippets: [Snippet], hidesDetails: Bool) {
        self.servers = Set(ShortcutRecords.entities(from: servers) {
            let entity = TermexServerEntity($0, hidesDetails: hidesDetails)
            return Entry(id: entity.id, name: entity.name, detail: entity.host)
        })
        self.snippets = Set(ShortcutRecords.entities(from: snippets) {
            let entity = TermexSnippetEntity($0, hidesDetails: hidesDetails)
            return Entry(id: entity.id, name: entity.name, detail: entity.destinationName)
        })
    }
}
