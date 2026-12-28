import Foundation
import os
import SwiftData
import SwiftUI
import TerminalKit
import UIKit

private struct TerminalThemePalette {
    let foregroundColor: UIColor
    let backgroundColor: UIColor
    let chromeBackgroundColor: UIColor
    let chromeForegroundColor: UIColor
    let chromeSecondaryColor: UIColor
    let chromeElevatedColor: UIColor
    let chromeBorderColor: UIColor
    let chromeOverlayColor: UIColor
    let preferredChromeColorScheme: ColorScheme
    let swatches: [UIColor]
}

enum TerminalThemeGroup: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }
}

enum PassphraseLifetime: String, CaseIterable, Identifiable {
    case session
    case fiveMinutes
    case fifteenMinutes
    case never

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .session: return "Until App Background"
        case .fiveMinutes: return "5 Minutes"
        case .fifteenMinutes: return "15 Minutes"
        case .never: return "Until Manual Clear"
        }
    }

    var cacheLifetime: TimeInterval? {
        switch self {
        case .session: return nil
        case .fiveMinutes: return 5 * 60
        case .fifteenMinutes: return 15 * 60
        case .never: return nil
        }
    }
}

enum IdleTimeout: String, CaseIterable, Identifiable {
    case off
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .fiveMinutes: return "5 Minutes"
        case .fifteenMinutes: return "15 Minutes"
        case .thirtyMinutes: return "30 Minutes"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .off: return nil
        case .fiveMinutes: return 5 * 60
        case .fifteenMinutes: return 15 * 60
        case .thirtyMinutes: return 30 * 60
        }
    }
}

enum BellMode: String, CaseIterable, Identifiable {
    case off
    case haptic
    case sound
    case both

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .haptic: return "Haptic"
        case .sound: return "Sound"
        case .both: return "Haptic + Sound"
        }
    }
}

enum LinkHandlingMode: String, CaseIterable, Identifiable {
    case off
    case automatic
    case confirmAll

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .automatic: return "Automatic"
        case .confirmAll: return "Ask First"
        }
    }
}

@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()
    private let store: AppSettingsDefaultsStore

    var terminalFontSize: Double {
        didSet { store.saveTerminalFontSize(terminalFontSize) }
    }
    var terminalFontName: String {
        didSet { store.saveTerminalFontName(terminalFontName) }
    }
    var terminalColorScheme: TerminalColorScheme {
        didSet { store.saveTerminalColorScheme(terminalColorScheme) }
    }
    var terminalRenderingBackend: TerminalRenderingBackend {
        didSet { store.saveTerminalRenderingBackend(terminalRenderingBackend) }
    }
    var keepScreenAwakeDuringSession: Bool {
        didSet { store.saveKeepScreenAwakeDuringSession(keepScreenAwakeDuringSession) }
    }
    var keepAliveEnabled: Bool {
        didSet { store.saveKeepAliveEnabled(keepAliveEnabled) }
    }
    var keepAliveInterval: Int {
        didSet { store.saveKeepAliveInterval(keepAliveInterval) }
    }
    var connectionTimeout: Int {
        didSet { store.saveConnectionTimeout(connectionTimeout) }
    }
    var extraKeyIDs: [String] {
        didSet { store.saveExtraKeyIDs(extraKeyIDs) }
    }
    var defaultKeyID: String? {
        didSet { store.saveDefaultKeyID(defaultKeyID) }
    }
    var passphraseLifetime: PassphraseLifetime {
        didSet { store.savePassphraseLifetime(passphraseLifetime) }
    }
    var idleTimeout: IdleTimeout {
        didSet { store.saveIdleTimeout(idleTimeout) }
    }
    var bellMode: BellMode {
        didSet { store.saveBellMode(bellMode) }
    }
    var linkHandlingMode: LinkHandlingMode {
        didSet { store.saveLinkHandlingMode(linkHandlingMode) }
    }
    var syncMode: SyncMode {
        didSet { store.saveSyncMode(syncMode) }
    }
    var defaultAllowClipboardWriting: Bool {
        didSet { store.saveDefaultAllowClipboardWriting(defaultAllowClipboardWriting) }
    }
    /// Neither stored nor offered: a server asks for the SSHFP check in its own form. Tests switch it on here.
    var defaultSSHFPCheck = AppSettingsValues.defaults.defaultSSHFPCheck

    static let minFontSize: Double = TerminalFontCatalog.minFontSize
    static let maxFontSize: Double = TerminalFontCatalog.maxFontSize

    static var availableFonts: [String] {
        TerminalFontCatalog.availableFonts
    }

    static func fontDisplayName(for fontName: String) -> String {
        TerminalFontCatalog.fontDisplayName(for: fontName)
    }

    static func previewFont(named fontName: String, size: Double) -> Font {
        TerminalFontCatalog.previewFont(named: fontName, size: size)
    }

    static func detectedMonospacedFonts() -> [String] {
        TerminalFontCatalog.detectedMonospacedFonts()
    }

    static func resetDetectedMonospacedFontsCacheForTesting() {
        TerminalFontCatalog.resetDetectedMonospacedFontsCacheForTesting()
    }

    static func isMonospacedFont(named fontName: String) -> Bool {
        TerminalFontCatalog.isMonospacedFont(named: fontName)
    }

    private init(store: AppSettingsDefaultsStore = .live) {
        self.store = store
        let values = store.load()
        self.terminalFontSize = values.terminalFontSize
        self.terminalFontName = values.terminalFontName
        self.terminalColorScheme = values.terminalColorScheme
        self.terminalRenderingBackend = values.terminalRenderingBackend
        self.keepScreenAwakeDuringSession = values.keepScreenAwakeDuringSession
        self.keepAliveEnabled = values.keepAliveEnabled
        self.keepAliveInterval = values.keepAliveInterval
        self.connectionTimeout = values.connectionTimeout
        self.extraKeyIDs = values.extraKeyIDs
        self.defaultKeyID = values.defaultKeyID
        self.passphraseLifetime = values.passphraseLifetime
        self.idleTimeout = values.idleTimeout
        self.bellMode = values.bellMode
        self.linkHandlingMode = values.linkHandlingMode
        self.syncMode = values.syncMode
        self.defaultAllowClipboardWriting = values.defaultAllowClipboardWriting
    }

    func resetToDefaults() {
        let values = AppSettingsValues.defaults
        terminalFontSize = values.terminalFontSize
        terminalFontName = values.terminalFontName
        terminalColorScheme = values.terminalColorScheme
        terminalRenderingBackend = values.terminalRenderingBackend
        keepScreenAwakeDuringSession = values.keepScreenAwakeDuringSession
        keepAliveEnabled = values.keepAliveEnabled
        keepAliveInterval = values.keepAliveInterval
        connectionTimeout = values.connectionTimeout
        extraKeyIDs = values.extraKeyIDs
        defaultKeyID = values.defaultKeyID
        passphraseLifetime = values.passphraseLifetime
        idleTimeout = values.idleTimeout
        bellMode = values.bellMode
        linkHandlingMode = values.linkHandlingMode
        syncMode = values.syncMode
        defaultAllowClipboardWriting = values.defaultAllowClipboardWriting
    }

    var runtimeDefaults: AppSettingsValues {
        var values = AppSettingsValues.defaults
        values.defaultAllowClipboardWriting = defaultAllowClipboardWriting
        values.defaultSSHFPCheck = defaultSSHFPCheck
        return values
    }
}

enum TerminalColorScheme: String, CaseIterable, Identifiable {
    case whiteOnBlack
    case blackOnWhite
    case phosphorGreen
    case amberCRT
    case ocean
    case nordNight
    case solarizedDark
    case paper
    case sepia
    case forestMist

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .whiteOnBlack: return "White on Black"
        case .blackOnWhite: return "Black on White"
        case .phosphorGreen: return "Phosphor Green"
        case .amberCRT: return "Amber CRT"
        case .ocean: return "Ocean"
        case .nordNight: return "Nord Night"
        case .solarizedDark: return "Solarized Dark"
        case .paper: return "Paper"
        case .sepia: return "Sepia"
        case .forestMist: return "Forest Mist"
        }
    }

    var detail: String {
        switch self {
        case .whiteOnBlack: return "Classic focused terminal look."
        case .blackOnWhite: return "Bright, paper-like shell view."
        case .phosphorGreen: return "Retro green glow without the gimmick."
        case .amberCRT: return "Warm amber tube vibe for long sessions."
        case .ocean: return "Cool cyan shell with darker deep-sea chrome."
        case .nordNight: return "Muted arctic dark theme with softer contrast."
        case .solarizedDark: return "Low-glare dark palette for heavy command work."
        case .paper: return "Soft bright canvas that stays readable in daylight."
        case .sepia: return "Warm cream background with ink-like contrast."
        case .forestMist: return "Gentle green-tinted light theme with calm chrome."
        }
    }

    var group: TerminalThemeGroup {
        switch self {
        case .whiteOnBlack, .phosphorGreen, .amberCRT, .ocean, .nordNight, .solarizedDark:
            return .dark
        case .blackOnWhite, .paper, .sepia, .forestMist:
            return .light
        }
    }

    private var palette: TerminalThemePalette {
        switch self {
        case .whiteOnBlack:
            return TerminalThemePalette(
                foregroundColor: .white,
                backgroundColor: .black,
                chromeBackgroundColor: .black,
                chromeForegroundColor: .white,
                chromeSecondaryColor: UIColor.white.withAlphaComponent(0.62),
                chromeElevatedColor: UIColor.white.withAlphaComponent(0.08),
                chromeBorderColor: UIColor.white.withAlphaComponent(0.1),
                chromeOverlayColor: UIColor.black.withAlphaComponent(0.76),
                preferredChromeColorScheme: .dark,
                swatches: [.black, .white, UIColor.white.withAlphaComponent(0.22)]
            )
        case .blackOnWhite:
            return TerminalThemePalette(
                foregroundColor: .black,
                backgroundColor: .white,
                chromeBackgroundColor: UIColor(white: 0.97, alpha: 1),
                chromeForegroundColor: .black,
                chromeSecondaryColor: UIColor.black.withAlphaComponent(0.58),
                chromeElevatedColor: UIColor.black.withAlphaComponent(0.06),
                chromeBorderColor: UIColor.black.withAlphaComponent(0.1),
                chromeOverlayColor: UIColor.white.withAlphaComponent(0.92),
                preferredChromeColorScheme: .light,
                swatches: [.white, .black, UIColor(white: 0.88, alpha: 1)]
            )
        case .phosphorGreen:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 0.60, green: 1.00, blue: 0.62, alpha: 1),
                backgroundColor: UIColor(red: 0.02, green: 0.08, blue: 0.04, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.03, green: 0.12, blue: 0.06, alpha: 1),
                chromeForegroundColor: UIColor(red: 0.75, green: 1.00, blue: 0.78, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.68, green: 0.89, blue: 0.71, alpha: 0.7),
                chromeElevatedColor: UIColor(red: 0.62, green: 1.00, blue: 0.66, alpha: 0.12),
                chromeBorderColor: UIColor(red: 0.62, green: 1.00, blue: 0.66, alpha: 0.18),
                chromeOverlayColor: UIColor(red: 0.02, green: 0.10, blue: 0.05, alpha: 0.86),
                preferredChromeColorScheme: .dark,
                swatches: [
                    UIColor(red: 0.02, green: 0.08, blue: 0.04, alpha: 1),
                    UIColor(red: 0.60, green: 1.00, blue: 0.62, alpha: 1),
                    UIColor(red: 0.20, green: 0.45, blue: 0.22, alpha: 1),
                ]
            )
        case .amberCRT:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 1.00, green: 0.77, blue: 0.38, alpha: 1),
                backgroundColor: UIColor(red: 0.10, green: 0.06, blue: 0.02, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.12, green: 0.08, blue: 0.03, alpha: 1),
                chromeForegroundColor: UIColor(red: 1.00, green: 0.82, blue: 0.48, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.95, green: 0.74, blue: 0.40, alpha: 0.7),
                chromeElevatedColor: UIColor(red: 1.00, green: 0.78, blue: 0.34, alpha: 0.12),
                chromeBorderColor: UIColor(red: 1.00, green: 0.75, blue: 0.28, alpha: 0.18),
                chromeOverlayColor: UIColor(red: 0.13, green: 0.08, blue: 0.03, alpha: 0.88),
                preferredChromeColorScheme: .dark,
                swatches: [
                    UIColor(red: 0.10, green: 0.06, blue: 0.02, alpha: 1),
                    UIColor(red: 1.00, green: 0.77, blue: 0.38, alpha: 1),
                    UIColor(red: 0.45, green: 0.29, blue: 0.08, alpha: 1),
                ]
            )
        case .ocean:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 0.66, green: 0.92, blue: 0.97, alpha: 1),
                backgroundColor: UIColor(red: 0.03, green: 0.07, blue: 0.12, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.04, green: 0.10, blue: 0.17, alpha: 1),
                chromeForegroundColor: UIColor(red: 0.76, green: 0.95, blue: 0.98, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.72, green: 0.87, blue: 0.92, alpha: 0.68),
                chromeElevatedColor: UIColor(red: 0.45, green: 0.76, blue: 0.85, alpha: 0.14),
                chromeBorderColor: UIColor(red: 0.45, green: 0.76, blue: 0.85, alpha: 0.18),
                chromeOverlayColor: UIColor(red: 0.03, green: 0.09, blue: 0.16, alpha: 0.86),
                preferredChromeColorScheme: .dark,
                swatches: [
                    UIColor(red: 0.03, green: 0.07, blue: 0.12, alpha: 1),
                    UIColor(red: 0.66, green: 0.92, blue: 0.97, alpha: 1),
                    UIColor(red: 0.14, green: 0.28, blue: 0.40, alpha: 1),
                ]
            )
        case .nordNight:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 0.85, green: 0.88, blue: 0.93, alpha: 1),
                backgroundColor: UIColor(red: 0.18, green: 0.20, blue: 0.25, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.20, green: 0.23, blue: 0.29, alpha: 1),
                chromeForegroundColor: UIColor(red: 0.89, green: 0.91, blue: 0.95, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.74, green: 0.79, blue: 0.86, alpha: 0.68),
                chromeElevatedColor: UIColor(red: 0.70, green: 0.76, blue: 0.86, alpha: 0.12),
                chromeBorderColor: UIColor(red: 0.72, green: 0.78, blue: 0.88, alpha: 0.16),
                chromeOverlayColor: UIColor(red: 0.17, green: 0.20, blue: 0.26, alpha: 0.88),
                preferredChromeColorScheme: .dark,
                swatches: [
                    UIColor(red: 0.18, green: 0.20, blue: 0.25, alpha: 1),
                    UIColor(red: 0.85, green: 0.88, blue: 0.93, alpha: 1),
                    UIColor(red: 0.35, green: 0.44, blue: 0.56, alpha: 1),
                ]
            )
        case .solarizedDark:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 0.51, green: 0.58, blue: 0.59, alpha: 1),
                backgroundColor: UIColor(red: 0.00, green: 0.17, blue: 0.21, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.01, green: 0.20, blue: 0.24, alpha: 1),
                chromeForegroundColor: UIColor(red: 0.58, green: 0.66, blue: 0.66, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.45, green: 0.55, blue: 0.56, alpha: 0.72),
                chromeElevatedColor: UIColor(red: 0.15, green: 0.60, blue: 0.53, alpha: 0.14),
                chromeBorderColor: UIColor(red: 0.17, green: 0.62, blue: 0.55, alpha: 0.18),
                chromeOverlayColor: UIColor(red: 0.01, green: 0.19, blue: 0.23, alpha: 0.88),
                preferredChromeColorScheme: .dark,
                swatches: [
                    UIColor(red: 0.00, green: 0.17, blue: 0.21, alpha: 1),
                    UIColor(red: 0.51, green: 0.58, blue: 0.59, alpha: 1),
                    UIColor(red: 0.15, green: 0.60, blue: 0.53, alpha: 1),
                ]
            )
        case .paper:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1),
                backgroundColor: UIColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.95, green: 0.94, blue: 0.90, alpha: 1),
                chromeForegroundColor: UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.24, green: 0.28, blue: 0.33, alpha: 0.62),
                chromeElevatedColor: UIColor(red: 0.10, green: 0.14, blue: 0.20, alpha: 0.06),
                chromeBorderColor: UIColor(red: 0.12, green: 0.17, blue: 0.22, alpha: 0.1),
                chromeOverlayColor: UIColor(red: 0.99, green: 0.98, blue: 0.95, alpha: 0.94),
                preferredChromeColorScheme: .light,
                swatches: [
                    UIColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1),
                    UIColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1),
                    UIColor(red: 0.86, green: 0.83, blue: 0.76, alpha: 1),
                ]
            )
        case .sepia:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 0.27, green: 0.17, blue: 0.09, alpha: 1),
                backgroundColor: UIColor(red: 0.96, green: 0.90, blue: 0.80, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.92, green: 0.85, blue: 0.73, alpha: 1),
                chromeForegroundColor: UIColor(red: 0.29, green: 0.19, blue: 0.10, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.38, green: 0.26, blue: 0.14, alpha: 0.62),
                chromeElevatedColor: UIColor(red: 0.32, green: 0.21, blue: 0.12, alpha: 0.08),
                chromeBorderColor: UIColor(red: 0.35, green: 0.24, blue: 0.14, alpha: 0.12),
                chromeOverlayColor: UIColor(red: 0.97, green: 0.92, blue: 0.84, alpha: 0.94),
                preferredChromeColorScheme: .light,
                swatches: [
                    UIColor(red: 0.96, green: 0.90, blue: 0.80, alpha: 1),
                    UIColor(red: 0.27, green: 0.17, blue: 0.09, alpha: 1),
                    UIColor(red: 0.70, green: 0.54, blue: 0.34, alpha: 1),
                ]
            )
        case .forestMist:
            return TerminalThemePalette(
                foregroundColor: UIColor(red: 0.15, green: 0.24, blue: 0.18, alpha: 1),
                backgroundColor: UIColor(red: 0.94, green: 0.98, blue: 0.95, alpha: 1),
                chromeBackgroundColor: UIColor(red: 0.89, green: 0.94, blue: 0.90, alpha: 1),
                chromeForegroundColor: UIColor(red: 0.13, green: 0.23, blue: 0.17, alpha: 1),
                chromeSecondaryColor: UIColor(red: 0.21, green: 0.33, blue: 0.25, alpha: 0.62),
                chromeElevatedColor: UIColor(red: 0.16, green: 0.31, blue: 0.21, alpha: 0.08),
                chromeBorderColor: UIColor(red: 0.16, green: 0.31, blue: 0.21, alpha: 0.12),
                chromeOverlayColor: UIColor(red: 0.95, green: 0.99, blue: 0.96, alpha: 0.94),
                preferredChromeColorScheme: .light,
                swatches: [
                    UIColor(red: 0.94, green: 0.98, blue: 0.95, alpha: 1),
                    UIColor(red: 0.15, green: 0.24, blue: 0.18, alpha: 1),
                    UIColor(red: 0.55, green: 0.72, blue: 0.60, alpha: 1),
                ]
            )
        }
    }

    var foregroundColor: UIColor { palette.foregroundColor }

    var backgroundColor: UIColor { palette.backgroundColor }

    var chromeBackgroundColor: UIColor { palette.chromeBackgroundColor }

    var chromeForegroundColor: UIColor { palette.chromeForegroundColor }

    var chromeSecondaryColor: UIColor { palette.chromeSecondaryColor }

    var chromeElevatedColor: UIColor { palette.chromeElevatedColor }

    var chromeBorderColor: UIColor { palette.chromeBorderColor }

    var chromeOverlayColor: UIColor { palette.chromeOverlayColor }

    var preferredChromeColorScheme: ColorScheme { palette.preferredChromeColorScheme }

    var swatches: [UIColor] { palette.swatches }
}

/// Wording for when a setting takes effect and what each reset touches.
enum SettingsEffectNotes {
    static let input = "A server with a clipboard setting of its own keeps it. Servers saved in an earlier version of Termex usually have one."
    static let connections = "Keep-alive, timeout and default key apply to new connections; open sessions keep their current values. The default key is selected for you when you add a server with Key or Auto sign-in, and it is used for servers that have no key of their own. The passphrase cache applies the next time a passphrase is cached. When a passphrase leaves the cache, a forwarded agent also stops signing with that key, unless the passphrase is saved with the key."
    static let session = "Keep Screen Awake applies immediately. Idle Session Timeout applies to sessions started or reconnected after the change. In a tmux session only your own input counts as activity, and the session goes on running on the server. In any other shell, output counts as well."
    static let sync = "Changing iCloud sync takes effect the next time Termex launches. Turning it off keeps the copy that is already in iCloud. You can delete that copy in the Settings app of your device, under your name, iCloud and Storage. Other devices that still sync can then lose these records too."
    static let resetKeeps = "Your servers, keys, known hosts and snippets are not affected, and App Lock stays as it is."
    static let wipeScope = "all servers, keys, certificates, known hosts, snippets, workspaces, saved credentials, transfer history, session logs and temporary files"
    static let wipeKeeps = "Finished downloads stay in Termex until you delete the app."
    private static let wipeReachesEveryDevice = "iCloud sync is on, so the servers, keys, certificates, snippets and workspaces also disappear from iCloud and from every other device that syncs with it. To wipe only this device, first turn off Sync with iCloud and restart Termex, and leave sync off here afterwards."

    // Pass the mode the store was opened with: a change to the switch only counts from the next launch.
    static func wipeTitle(syncMode: SyncMode) -> String {
        syncMode == .appleCloud ? "Wipe All App Data on Every Device?" : "Wipe All App Data?"
    }

    static func wipeButton(syncMode: SyncMode) -> String {
        syncMode == .appleCloud ? "Wipe on Every Device" : "Wipe Everything"
    }

    static func wipeMessage(syncMode: SyncMode) -> String {
        let reach = syncMode == .appleCloud ? " \(wipeReachesEveryDevice)" : ""
        return "This deletes \(wipeScope) from this device.\(reach) \(wipeKeeps) This cannot be undone."
    }

    static func wipeFooter(syncMode: SyncMode) -> String {
        let reach = syncMode == .appleCloud ? " \(wipeReachesEveryDevice)" : ""
        return "Wipe All App Data deletes \(wipeScope).\(reach) \(wipeKeeps)"
    }
}

struct SettingsView: View {
    @Bindable private var settings = AppSettings.shared
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModeManager.self) private var appModeManager
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @AppStorage("missingLocalSecretsCount") private var missingLocalSecretsCount = 0
    @AppStorage(TerminalInputSession.asksBeforePasteDefaultsKey) private var asksBeforeMultiLinePaste = true
    @State private var fontSize: Double
    @State private var showingWipeConfirmation = false
    @State private var showingResetConfirmation = false
    @State private var wipeErrorMessage: String?
    @State private var demoExitErrorMessage: String?
    @State private var accountProblem: CloudKitSyncFailure?
    private let launchSyncMode = TermexModelContainerFactory.launchSyncMode
    private let syncStatus = CloudKitSyncStatus.shared
    private let unlockCache = KeyUnlockCache.shared

    init() {
        _fontSize = State(initialValue: AppSettings.shared.terminalFontSize)
    }

    private var syncToICloudBinding: Binding<Bool> {
        Binding(
            get: { settings.syncMode == .appleCloud },
            set: { settings.syncMode = $0 ? .appleCloud : .localOnly }
        )
    }

    var body: some View {
        Form {
        Section {
            terminalPreviewCard

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Font Size")
                    Spacer()
                    Text("\(Int(fontSize)) pt")
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: $fontSize,
                    in: AppSettings.minFontSize...AppSettings.maxFontSize,
                    step: 1
                ) {
                    Text("Font Size")
                } minimumValueLabel: {
                    Text("\(Int(AppSettings.minFontSize))")
                        .font(TermexDesign.Typography.metadata)
                } maximumValueLabel: {
                    Text("\(Int(AppSettings.maxFontSize))")
                        .font(TermexDesign.Typography.metadata)
                }
                .onChange(of: fontSize) { _, newValue in
                    settings.terminalFontSize = newValue
                }
            }

            Picker("Font", selection: $settings.terminalFontName) {
                ForEach(AppSettings.availableFonts, id: \.self) { font in
                    Text(AppSettings.fontDisplayName(for: font))
                        .font(AppSettings.previewFont(named: font, size: 14))
                        .tag(font)
                }
            }

            NavigationLink {
                ColorSchemePickerView()
            } label: {
                SettingsFeatureRow(
                    title: "Colour Scheme",
                    subtitle: settings.terminalColorScheme.displayName
                )
            }
            .accessibilityIdentifier("settings.colorScheme")

            NavigationLink {
                TerminalRendererPickerView()
            } label: {
                SettingsFeatureRow(
                    title: "Terminal Renderer",
                    subtitle: settings.terminalRenderingBackend.displayName
                )
            }
            .accessibilityIdentifier("settings.renderer")
            .accessibilityValue(settings.terminalRenderingBackend.displayName)
        } header: {
            Text("Appearance")
        }

        Section {
            NavigationLink {
                ExtraKeysSettingsView()
            } label: {
                SettingsFeatureRow(
                    title: "Extra Keys",
                    subtitle: "\(settings.extraKeyIDs.count) enabled"
                )
            }
            .accessibilityIdentifier("settings.extraKeys")

            Picker("Bell", selection: $settings.bellMode) {
                ForEach(BellMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Picker("Links", selection: $settings.linkHandlingMode) {
                ForEach(LinkHandlingMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle("Ask Before Pasting Several Lines", isOn: $asksBeforeMultiLinePaste)
                .accessibilityIdentifier("settings.asksBeforeMultiLinePaste")

            Toggle("Allow Servers to Copy to the Clipboard", isOn: $settings.defaultAllowClipboardWriting)
                .accessibilityIdentifier("settings.allowClipboardWriting")
        } header: {
            Text("Input")
        } footer: {
            Text(SettingsEffectNotes.input)
        }

        Section {
            Toggle("Keep-Alive", isOn: $settings.keepAliveEnabled)

            if settings.keepAliveEnabled {
                Picker("Keep-Alive Interval", selection: $settings.keepAliveInterval) {
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                    Text("60 seconds").tag(60)
                    Text("120 seconds").tag(120)
                }
            }

            Picker("Connection Timeout", selection: $settings.connectionTimeout) {
                Text("10 seconds").tag(10)
                Text("15 seconds").tag(15)
                Text("30 seconds").tag(30)
                Text("60 seconds").tag(60)
            }

            Picker("Passphrase Cache", selection: $settings.passphraseLifetime) {
                ForEach(PassphraseLifetime.allCases) { lifetime in
                    Text(lifetime.displayName).tag(lifetime)
                }
            }

            Button("Clear Cached Passphrases") {
                unlockCache.clearAll()
            }
            .disabled(unlockCache.passphrasesByID.isEmpty && unlockCache.unlockedIDs.isEmpty)
            .accessibilityIdentifier("settings.clearCachedPassphrases")

            Picker("Default Key", selection: $settings.defaultKeyID) {
                Text("None").tag(nil as String?)
                ForEach(keys) { key in
                    Text(key.displayName).tag(key.keychainID as String?)
                }
            }
            .accessibilityIdentifier("settings.defaultKey")
        } header: {
            Text("Connections")
        } footer: {
            Text(SettingsEffectNotes.connections)
        }

        Section {
            Toggle("Keep Screen Awake During Session", isOn: $settings.keepScreenAwakeDuringSession)

            Picker("Idle Session Timeout", selection: $settings.idleTimeout) {
                ForEach(IdleTimeout.allCases) { timeout in
                    Text(timeout.displayName).tag(timeout)
                }
            }
        } header: {
            Text("Session Behaviour")
        } footer: {
            Text(SettingsEffectNotes.session)
        }

        Section {
            syncRows

            NavigationLink {
                AppLockSettingsView()
            } label: {
                SettingsFeatureRow(
                    title: "App Lock",
                    subtitle: AppLockCoordinator.shared.isEnabled ? "Enabled" : "Off"
                )
            }
            .accessibilityIdentifier("settings.appLock")

            NavigationLink {
                ServerTransferView()
            } label: {
                SettingsFeatureRow(
                    title: "Server Transfer",
                    subtitle: "Export or import an encrypted archive"
                )
            }
        } header: {
            Text("Data")
        } footer: {
            // What syncs is named whatever the switch says, so that it can be read before switching on.
            Text("\(SyncMode.appleCloud.detail) \(SettingsEffectNotes.sync)")
        }

        demoModeSection

        Section {
            NavigationLink {
                AdvancedCapabilitiesView()
            } label: {
                SettingsFeatureRow(
                    title: "Capabilities",
                    subtitle: AdvancedCapabilityCatalog.summary(statuses: advancedCapabilityStatuses)
                )
            }
            .accessibilityIdentifier("settings.capabilities")

            NavigationLink {
                DiagnosticsView()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFeatureRow(
                        title: "Diagnostics",
                        subtitle: "Reports, logs, and connection detail"
                    )
                    if missingLocalSecretsCount > 0 {
                        Text(TermexDesign.plural(missingLocalSecretsCount, "credential issue"))
                            .font(TermexDesign.Typography.badge)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .accessibilityIdentifier("settings.diagnostics")
            .accessibilityLabel("Diagnostics")

            if missingLocalSecretsCount > 0 {
                Text("Some synced credentials need to be re-imported on this device before those servers or keys will work.")
                    .font(TermexDesign.Typography.metadata)
                    .foregroundStyle(.secondary)
            }

            if let contactURL = URL(string: "mailto:contact+termex@magrathean.uk") {
                Link("Contact Developer", destination: contactURL)
            }
            if let termsURL = URL(string: "https://magrathean.uk/solutions/termex/terms/") {
                Link("Terms of Service", destination: termsURL)
            }
            if let privacyURL = URL(string: "https://magrathean.uk/solutions/termex/privacy/") {
                Link("Privacy Policy", destination: privacyURL)
            }

            HStack {
                Text("Version")
                Spacer()
                Text(
                    "v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1")
                )
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("Support")
        }

        Section {
            Button("Reset Settings to Defaults") {
                showingResetConfirmation = true
            }
            .foregroundStyle(.red)

            Button("Wipe All App Data", role: .destructive) {
                showingWipeConfirmation = true
            }
        } header: {
            Text("Reset")
        } footer: {
            Text("Reset Settings changes only the preferences above. \(SettingsEffectNotes.resetKeeps) \(SettingsEffectNotes.wipeFooter(syncMode: launchSyncMode))")
        }
        }
        .navigationTitle("Settings")
        .screenTitleStyle()
        .alert(
            "Reset Settings to Defaults?",
            isPresented: $showingResetConfirmation
        ) {
            Button("Reset Settings", role: .destructive) {
                settings.resetToDefaults()
                asksBeforeMultiLinePaste = true
                fontSize = settings.terminalFontSize
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This resets every preference on this screen, including iCloud sync (which applies at the next launch). \(SettingsEffectNotes.resetKeeps)")
        }
        .alert(
            SettingsEffectNotes.wipeTitle(syncMode: launchSyncMode),
            isPresented: $showingWipeConfirmation
        ) {
            Button(SettingsEffectNotes.wipeButton(syncMode: launchSyncMode), role: .destructive) {
                wipeAllAppData()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SettingsEffectNotes.wipeMessage(syncMode: launchSyncMode))
        }
        .alert(
            "Reset Failed",
            isPresented: Binding(
                get: { wipeErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        wipeErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK") {
                wipeErrorMessage = nil
            }
        } message: {
            Text(wipeErrorMessage ?? "Unknown error")
        }
    }

    @ViewBuilder private var syncRows: some View {
        Toggle("Sync with iCloud", isOn: syncToICloudBinding)
            .disabled(appModeManager.isDemoMode)
            .accessibilityIdentifier("settings.iCloudSync")
            .task(id: settings.syncMode) {
                let problem = settings.syncMode == .appleCloud ? await CloudKitSyncStatus.accountProblem() : nil
                guard !Task.isCancelled else { return }
                accountProblem = problem
            }

        if let line = SyncStatusLine(
            selected: settings.syncMode,
            launched: launchSyncMode,
            isDemoMode: appModeManager.isDemoMode,
            accountProblem: accountProblem,
            failure: syncStatus.failure,
            lastSuccess: syncStatus.lastSuccess
        ) {
            Text(line.text)
                .font(TermexDesign.Typography.metadata)
                .foregroundStyle(line.isProblem ? Color.orange : Color.secondary)
                .accessibilityIdentifier("settings.iCloudSync.status")
        }
    }

    private var demoModeSection: some View {
        Section {
            if appModeManager.isDemoMode {
                Button("Exit Demo Mode") {
                    exitDemoMode()
                }
                .accessibilityIdentifier("settings.exitDemoMode")
                .alert(
                    "Demo Mode Is Still On",
                    isPresented: Binding(
                        get: { demoExitErrorMessage != nil },
                        set: { if !$0 { demoExitErrorMessage = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(demoExitErrorMessage ?? "Unknown error")
                }
            } else {
                Button("Enter Demo Mode") {
                    enterDemoMode()
                }
                .disabled(demoModeBlocker != nil)
                .accessibilityIdentifier("settings.enterDemoMode")
            }
        } header: {
            Text("Demo Mode")
        } footer: {
            if appModeManager.isDemoMode {
                Text("Exiting removes the sample servers, workspace and snippets you have not changed. Your own items stay. A sample you edited stays but will not connect until you change its host.")
            } else {
                Text(demoModeBlocker ?? "Demo Mode adds sample servers, a workspace and snippets that work without a server. Live connections and iCloud sync are off until you exit it.")
            }
        }
    }

    private var terminalPreviewCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .top))

            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Terminal Preview")
                        .font(TermexDesign.Typography.rowTitle)
                    Text(settings.terminalColorScheme.detail)
                        .font(TermexDesign.Typography.metadata)
                        .foregroundStyle(.secondary)
                }
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 12)
                }
                Text(settings.terminalColorScheme.displayName)
                    .font(TermexDesign.Typography.badge)
                    .foregroundStyle(.secondary)
            }

            // Terminal sample in the theme's own colours; this is terminal rendering, not chrome.
            TerminalPreviewSampleView(
                scheme: settings.terminalColorScheme,
                fontName: settings.terminalFontName,
                fontSize: fontSize
            )
        }
        .padding(.vertical, 4)
    }

    private var advancedCapabilityStatuses: [AdvancedCapabilityStatus] {
        AdvancedCapabilityCatalog.statuses()
    }

    private func wipeAllAppData() {
        Task {
            do {
                let result = try await AppDataWipePolicy
                    .live(appModeManager: appModeManager)
                    .wipeAllAppData(in: modelContext)
                fontSize = settings.terminalFontSize
                AppDataWipeNotice.shared.message = result.message
            } catch {
                wipeErrorMessage = "Unable to wipe app data: \(error.localizedDescription)"
            }
        }
    }
}

private struct AdvancedCapabilitiesView: View {
    private let statuses = AdvancedCapabilityCatalog.statuses()

    var body: some View {
        List {
            Section {
                ForEach(statuses) { status in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: iconName(for: status.availability))
                            .font(TermexDesign.Typography.rowTitle)
                            .foregroundStyle(color(for: status.availability))
                            .frame(width: 26)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(status.title)
                                    .font(TermexDesign.Typography.rowTitle)
                                Spacer(minLength: 12)
                                Text(status.availability.label)
                                    .font(TermexDesign.Typography.badge)
                                    .foregroundStyle(color(for: status.availability))
                            }
                            Text(status.detail)
                                .font(TermexDesign.Typography.metadata)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("settings.capability.\(status.capability.rawValue)")
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .navigationTitle("Capabilities")
    }

    private func iconName(for availability: AdvancedCapabilityStatus.Availability) -> String {
        switch availability {
        case .ready:
            return "checkmark"
        case .needsConfiguration:
            return "gearshape"
        case .partial:
            return "exclamationmark.triangle.fill"
        case .blocked:
            return "xmark"
        }
    }

    private func color(for availability: AdvancedCapabilityStatus.Availability) -> Color {
        switch availability {
        case .ready:
            return .green
        case .needsConfiguration:
            return .blue
        case .partial:
            return .orange
        case .blocked:
            return .red
        }
    }
}

private struct TerminalRendererPickerView: View {
    @Bindable private var settings = AppSettings.shared
    private let backends: [TerminalRenderingBackend] = [.metalExperimental, .swiftTerm]

    var body: some View {
        List {
            Section {
                ForEach(backends, id: \.self) { backend in
                    Button {
                        settings.terminalRenderingBackend = backend
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(backend.displayName)
                                    .font(TermexDesign.Typography.rowTitle)
                                    .foregroundStyle(.primary)
                                Text(backend.detail)
                                    .font(TermexDesign.Typography.metadata)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if settings.terminalRenderingBackend == backend {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityIdentifier("settings.renderer.\(backend.accessibilityIdentifierSuffix)")
                    .accessibilityValue(settings.terminalRenderingBackend == backend ? "Selected" : "Not Selected")
                }
            } footer: {
                Text("This is your preferred renderer. Metal is the default. If it fails, Termex switches that terminal to Compatibility automatically; the connection report shows the active renderer and lets you retry Metal.")
            }
        }
        .navigationTitle("Terminal Renderer")
    }
}

private struct SettingsFeatureRow: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(TermexDesign.Typography.metadata)
                .foregroundStyle(.secondary)
        }
    }
}


extension SettingsView {
    @MainActor
    fileprivate var demoModeBlocker: String? {
        AppModeManager.demoModeBlocker(
            // A tmux session that waits to be resumed would be forgotten when Demo Mode ends.
            hasSessions: !SessionStore.shared.sessionServerIDs.isEmpty || SessionResumeStore.load() != nil,
            hasTransfers: TransferEngineRegistry.shared.hasUnfinishedTransfers,
            isSyncing: launchSyncMode == .appleCloud
        )
    }

    /// `ContentGate` adds the samples when the mode changes.
    @MainActor
    fileprivate func enterDemoMode() {
        guard demoModeBlocker == nil else { return }
        appModeManager.isDemoMode = true
    }

    /// The samples go first. If that fails, Demo Mode stays on with its simulated sessions and the saved
    /// routes, because the next launch without it could copy the samples to iCloud.
    @MainActor
    fileprivate func exitDemoMode() {
        do {
            try DemoSamples.purgeInIsolation(behind: modelContext)
        } catch {
            Log.general.error("Failed to remove demo samples: \(error.localizedDescription, privacy: .private)")
            demoExitErrorMessage = DemoSamples.exitFailedMessage(for: error)
            return
        }
        SessionStore.shared.removeAll()
        appModeManager.isDemoMode = false
    }
}
