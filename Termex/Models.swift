import Foundation

// MARK: - SSH Models

struct TerminalTheme: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var backgroundHex: String
    var foregroundHex: String
    var cursorHex: String

    init(
        id: UUID = UUID(),
        name: String,
        backgroundHex: String,
        foregroundHex: String,
        cursorHex: String
    ) {
        self.id = id
        self.name = name
        self.backgroundHex = backgroundHex
        self.foregroundHex = foregroundHex
        self.cursorHex = cursorHex
    }
}

struct TerminalClip: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var command: String
    var serverID: UUID?

    init(id: UUID = UUID(), title: String, command: String, serverID: UUID? = nil) {
        self.id = id
        self.title = title
        self.command = command
        self.serverID = serverID
    }
}
