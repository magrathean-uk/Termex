import Foundation
import SwiftData

enum ThemeCatalog {
    static let basicID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    static var defaultThemeID: UUID { basicID }

    static let presets: [ThemeRecord] = [
        ThemeRecord(
            id: basicID,
            name: "Default",
            backgroundHex: "000000",
            foregroundHex: "FFFFFF",
            cursorHex: "FFFFFF",
            ansiPaletteHex: [
                "FFFFFF", "FF6E67", "5FFA68", "FFFB67", "6871FF", "FF76FF", "5FFDFF", "FFFFFF",
                "FFFFFF", "FF6E67", "5FFA68", "FFFB67", "6871FF", "FF76FF", "5FFDFF", "FFFFFF"
            ]
        )
    ]

    static func seedIfNeeded(modelContext: ModelContext) {
        let descriptor = FetchDescriptor<ThemeRecord>()
        let existingThemes = (try? modelContext.fetch(descriptor)) ?? []
        
        // Remove any old themes that are not in the new presets
        for theme in existingThemes {
            if !presets.contains(where: { $0.id == theme.id }) {
                modelContext.delete(theme)
            }
        }

        // Add the default theme if missing
        for theme in presets {
            if !existingThemes.contains(where: { $0.id == theme.id }) {
                modelContext.insert(theme)
            }
        }
        
        try? modelContext.save()
    }

    static func macOSCompatibleThemes(from themes: [ThemeRecord]) -> [ThemeRecord] {
        themes
    }
}