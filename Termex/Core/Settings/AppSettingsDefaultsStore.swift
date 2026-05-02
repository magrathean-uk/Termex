import Foundation
import TerminalKit

struct AppSettingsValues: Equatable {
    var terminalFontSize: Double
    var terminalFontName: String
    var terminalColorScheme: TerminalColorScheme
    var terminalRenderingBackend: TerminalRenderingBackend
    var keepScreenAwakeDuringSession: Bool
    var keepAliveEnabled: Bool
    var keepAliveInterval: Int
    var connectionTimeout: Int
    var extraKeyIDs: [String]
    var defaultKeyID: String?
    var passphraseLifetime: PassphraseLifetime
    var idleTimeout: IdleTimeout
    var bellMode: BellMode
    var linkHandlingMode: LinkHandlingMode
    var syncMode: SyncMode
    var defaultTerminalType: String
    var defaultTerminalTextEncoding: TerminalTextEncoding
    var defaultMouseReporting: Bool
    var defaultOptionAsMeta: Bool
    var defaultDeleteSendsBackspace: Bool
    var defaultForceLineMode: Bool
    var defaultAllowClipboardWriting: Bool
    var defaultCloseOnDisconnect: Bool
    var defaultSSHFPCheck: Bool
    var defaultAgentForwarding: Bool

    static var defaults: Self {
        Self(
            terminalFontSize: 14.0,
            terminalFontName: "Menlo",
            terminalColorScheme: .whiteOnBlack,
            terminalRenderingBackend: TerminalRenderingBackend.productDefault,
            keepScreenAwakeDuringSession: false,
            keepAliveEnabled: true,
            keepAliveInterval: 30,
            connectionTimeout: 15,
            extraKeyIDs: ExtraKey.defaultKeys.map(\.rawValue),
            defaultKeyID: nil,
            passphraseLifetime: .fiveMinutes,
            idleTimeout: .off,
            bellMode: .haptic,
            linkHandlingMode: .automatic,
            syncMode: SyncMode.defaultMode,
            defaultTerminalType: "xterm-256color",
            defaultTerminalTextEncoding: .utf8,
            defaultMouseReporting: true,
            defaultOptionAsMeta: true,
            defaultDeleteSendsBackspace: false,
            defaultForceLineMode: false,
            defaultAllowClipboardWriting: true,
            defaultCloseOnDisconnect: false,
            defaultSSHFPCheck: false,
            defaultAgentForwarding: false
        )
    }
}

struct AppSettingsDefaultsStore: Sendable {
    private enum Keys {
        static let terminalFontSize = "terminalFontSize"
        static let terminalFontName = "terminalFontName"
        static let terminalColorScheme = "terminalColorScheme"
        static let terminalRenderingBackend = TerminalRenderingBackend.userDefaultsKey
        static let keepScreenAwakeDuringSession = "keepScreenAwakeDuringSession"
        static let keepAliveEnabled = "keepAliveEnabled"
        static let keepAliveInterval = "keepAliveInterval"
        static let connectionTimeout = "connectionTimeout"
        static let extraKeyIDs = "extraKeyIDs"
        static let defaultKeyID = "defaultKeyID"
        static let passphraseLifetime = "passphraseLifetime"
        static let idleTimeout = "idleTimeout"
        static let bellMode = "bellMode"
        static let linkHandlingMode = "linkHandlingMode"
        static let syncMode = SyncMode.defaultsKey
        static let defaultTerminalType = "defaultTerminalType"
        static let defaultTerminalTextEncoding = "defaultTerminalTextEncoding"
        static let defaultMouseReporting = "defaultMouseReporting"
        static let defaultOptionAsMeta = "defaultOptionAsMeta"
        static let defaultDeleteSendsBackspace = "defaultDeleteSendsBackspace"
        static let defaultForceLineMode = "defaultForceLineMode"
        static let defaultAllowClipboardWriting = "defaultAllowClipboardWriting"
        static let defaultCloseOnDisconnect = "defaultCloseOnDisconnect"
        static let defaultSSHFPCheck = "defaultSSHFPCheck"
        static let defaultAgentForwarding = "defaultAgentForwarding"
    }

    static let live = Self(defaults: .live)

    private let defaults: DefaultsAdapter
    private let environment: [String: String]

    init(
        defaults: DefaultsAdapter,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.defaults = defaults
        self.environment = environment
    }

    func load() -> AppSettingsValues {
        let fallback = AppSettingsValues.defaults
        return AppSettingsValues(
            terminalFontSize: defaults.double(Keys.terminalFontSize) ?? fallback.terminalFontSize,
            terminalFontName: defaults.string(Keys.terminalFontName) ?? fallback.terminalFontName,
            terminalColorScheme: TerminalColorScheme(
                rawValue: defaults.string(Keys.terminalColorScheme) ?? fallback.terminalColorScheme.rawValue
            ) ?? fallback.terminalColorScheme,
            terminalRenderingBackend: loadTerminalRenderingBackend(fallback: fallback.terminalRenderingBackend),
            keepScreenAwakeDuringSession: bool(Keys.keepScreenAwakeDuringSession, fallback: fallback.keepScreenAwakeDuringSession),
            keepAliveEnabled: bool(Keys.keepAliveEnabled, fallback: fallback.keepAliveEnabled),
            keepAliveInterval: defaults.int(Keys.keepAliveInterval) ?? fallback.keepAliveInterval,
            connectionTimeout: defaults.int(Keys.connectionTimeout) ?? fallback.connectionTimeout,
            extraKeyIDs: defaults.stringArray(Keys.extraKeyIDs) ?? fallback.extraKeyIDs,
            defaultKeyID: defaults.string(Keys.defaultKeyID),
            passphraseLifetime: PassphraseLifetime(
                rawValue: defaults.string(Keys.passphraseLifetime) ?? fallback.passphraseLifetime.rawValue
            ) ?? fallback.passphraseLifetime,
            idleTimeout: IdleTimeout(
                rawValue: defaults.string(Keys.idleTimeout) ?? fallback.idleTimeout.rawValue
            ) ?? fallback.idleTimeout,
            bellMode: BellMode(rawValue: defaults.string(Keys.bellMode) ?? fallback.bellMode.rawValue) ?? fallback.bellMode,
            linkHandlingMode: LinkHandlingMode(
                rawValue: defaults.string(Keys.linkHandlingMode) ?? fallback.linkHandlingMode.rawValue
            ) ?? fallback.linkHandlingMode,
            syncMode: SyncMode(rawValue: defaults.string(Keys.syncMode) ?? fallback.syncMode.rawValue) ?? fallback.syncMode,
            defaultTerminalType: defaults.string(Keys.defaultTerminalType) ?? fallback.defaultTerminalType,
            defaultTerminalTextEncoding: TerminalTextEncoding(
                rawValue: defaults.string(Keys.defaultTerminalTextEncoding) ?? fallback.defaultTerminalTextEncoding.rawValue
            ) ?? fallback.defaultTerminalTextEncoding,
            defaultMouseReporting: bool(Keys.defaultMouseReporting, fallback: fallback.defaultMouseReporting),
            defaultOptionAsMeta: bool(Keys.defaultOptionAsMeta, fallback: fallback.defaultOptionAsMeta),
            defaultDeleteSendsBackspace: bool(Keys.defaultDeleteSendsBackspace, fallback: fallback.defaultDeleteSendsBackspace),
            defaultForceLineMode: bool(Keys.defaultForceLineMode, fallback: fallback.defaultForceLineMode),
            defaultAllowClipboardWriting: bool(Keys.defaultAllowClipboardWriting, fallback: fallback.defaultAllowClipboardWriting),
            defaultCloseOnDisconnect: bool(Keys.defaultCloseOnDisconnect, fallback: fallback.defaultCloseOnDisconnect),
            defaultSSHFPCheck: bool(Keys.defaultSSHFPCheck, fallback: fallback.defaultSSHFPCheck),
            defaultAgentForwarding: bool(Keys.defaultAgentForwarding, fallback: fallback.defaultAgentForwarding)
        )
    }

    func saveTerminalFontSize(_ value: Double) {
        defaults.setDouble(value, Keys.terminalFontSize)
    }

    func saveTerminalFontName(_ value: String) {
        defaults.setString(value, Keys.terminalFontName)
    }

    func saveTerminalColorScheme(_ value: TerminalColorScheme) {
        defaults.setString(value.rawValue, Keys.terminalColorScheme)
    }

    func saveTerminalRenderingBackend(_ value: TerminalRenderingBackend) {
        defaults.setString(value.rawValue, Keys.terminalRenderingBackend)
    }

    func saveKeepScreenAwakeDuringSession(_ value: Bool) {
        defaults.setBool(value, Keys.keepScreenAwakeDuringSession)
    }

    func saveKeepAliveEnabled(_ value: Bool) {
        defaults.setBool(value, Keys.keepAliveEnabled)
    }

    func saveKeepAliveInterval(_ value: Int) {
        defaults.setInt(value, Keys.keepAliveInterval)
    }

    func saveConnectionTimeout(_ value: Int) {
        defaults.setInt(value, Keys.connectionTimeout)
    }

    func saveExtraKeyIDs(_ value: [String]) {
        defaults.setStringArray(value, Keys.extraKeyIDs)
    }

    func saveDefaultKeyID(_ value: String?) {
        if let value {
            defaults.setString(value, Keys.defaultKeyID)
        } else {
            defaults.remove(Keys.defaultKeyID)
        }
    }

    func savePassphraseLifetime(_ value: PassphraseLifetime) {
        defaults.setString(value.rawValue, Keys.passphraseLifetime)
    }

    func saveIdleTimeout(_ value: IdleTimeout) {
        defaults.setString(value.rawValue, Keys.idleTimeout)
    }

    func saveBellMode(_ value: BellMode) {
        defaults.setString(value.rawValue, Keys.bellMode)
    }

    func saveLinkHandlingMode(_ value: LinkHandlingMode) {
        defaults.setString(value.rawValue, Keys.linkHandlingMode)
    }

    func saveSyncMode(_ value: SyncMode) {
        defaults.setString(value.rawValue, Keys.syncMode)
    }

    func saveDefaultTerminalType(_ value: String) {
        defaults.setString(value, Keys.defaultTerminalType)
    }

    func saveDefaultTerminalTextEncoding(_ value: TerminalTextEncoding) {
        defaults.setString(value.rawValue, Keys.defaultTerminalTextEncoding)
    }

    func saveDefaultMouseReporting(_ value: Bool) {
        defaults.setBool(value, Keys.defaultMouseReporting)
    }

    func saveDefaultOptionAsMeta(_ value: Bool) {
        defaults.setBool(value, Keys.defaultOptionAsMeta)
    }

    func saveDefaultDeleteSendsBackspace(_ value: Bool) {
        defaults.setBool(value, Keys.defaultDeleteSendsBackspace)
    }

    func saveDefaultForceLineMode(_ value: Bool) {
        defaults.setBool(value, Keys.defaultForceLineMode)
    }

    func saveDefaultAllowClipboardWriting(_ value: Bool) {
        defaults.setBool(value, Keys.defaultAllowClipboardWriting)
    }

    func saveDefaultCloseOnDisconnect(_ value: Bool) {
        defaults.setBool(value, Keys.defaultCloseOnDisconnect)
    }

    func saveDefaultSSHFPCheck(_ value: Bool) {
        defaults.setBool(value, Keys.defaultSSHFPCheck)
    }

    func saveDefaultAgentForwarding(_ value: Bool) {
        defaults.setBool(value, Keys.defaultAgentForwarding)
    }

    private func bool(_ key: String, fallback: Bool) -> Bool {
        defaults.objectExists(key) ? defaults.bool(key) : fallback
    }

    private func loadTerminalRenderingBackend(fallback: TerminalRenderingBackend) -> TerminalRenderingBackend {
        if let rawValue = environment[TerminalRenderingBackend.environmentKey] {
            return TerminalRenderingBackend.resolved(rawValue: rawValue)
        }
        guard let storedValue = defaults.string(Keys.terminalRenderingBackend) else {
            return fallback
        }
        return TerminalRenderingBackend.resolved(rawValue: storedValue)
    }
}
