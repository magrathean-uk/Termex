import Foundation

enum SettingsDefaults {
    static let themeIDKey = "settings.defaultThemeID"
    static let fontSizeKey = "settings.defaultFontSize"
    static let agentForwardingKey = "settings.defaultAgentForwarding"
    static let agentForwardingKeyIDsKey = "settings.agentForwardingKeyIDs"
    static let fontNameKey = "settings.defaultFontName"
    static let keepDisplayOnKey = "settings.keepDisplayOn"
    static let globalKeyIDKey = "settings.globalKeyID"
    static let appAppearanceKey = "settings.appAppearance"
    static let sshConfigBookmarkKey = "settings.sshConfigBookmark"

    static var themeID: UUID {
        if let stored = UserDefaults.standard.string(forKey: themeIDKey),
           let parsed = UUID(uuidString: stored) {
            return parsed
        }
        return ThemeCatalog.defaultThemeID
    }

    static var fontSize: Double {
        let value = UserDefaults.standard.double(forKey: fontSizeKey)
        return value == 0 ? 12 : value
    }

    static var agentForwarding: Bool {
        if UserDefaults.standard.object(forKey: agentForwardingKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: agentForwardingKey)
    }

    static var agentForwardingKeyIDs: [String] {
        get {
            UserDefaults.standard.stringArray(forKey: agentForwardingKeyIDsKey) ?? []
        }
        set {
            UserDefaults.standard.set(newValue, forKey: agentForwardingKeyIDsKey)
        }
    }

    static var globalKeyID: String? {
        let value = UserDefaults.standard.string(forKey: globalKeyIDKey) ?? ""
        return value.isEmpty ? nil : value
    }

    static var fontName: String? {
        let value = UserDefaults.standard.string(forKey: fontNameKey) ?? ""
        return value.isEmpty ? nil : value
    }

    static var sshConfigBookmark: Data? {
        get {
            UserDefaults.standard.data(forKey: sshConfigBookmarkKey)
        }
        set {
            if let data = newValue {
                UserDefaults.standard.set(data, forKey: sshConfigBookmarkKey)
            } else {
                UserDefaults.standard.removeObject(forKey: sshConfigBookmarkKey)
            }
        }
    }
}
