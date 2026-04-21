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

    private enum Keys {
        static let terminalFontSize = "terminalFontSize"
        static let terminalFontName = "terminalFontName"
        static let terminalColorScheme = "terminalColorScheme"
        static let keepScreenAwakeDuringSession = "keepScreenAwakeDuringSession"
        static let keepAliveEnabled = "keepAliveEnabled"
        static let keepAliveInterval = "keepAliveInterval"
        static let connectionTimeout = "connectionTimeout"
        static let extraKeyIDs = "extraKeyIDs"
        static let passphraseLifetime = "passphraseLifetime"
        static let idleTimeout = "idleTimeout"
        static let bellMode = "bellMode"
        static let linkHandlingMode = "linkHandlingMode"
        static let syncMode = SyncMode.defaultsKey
    }

    var terminalFontSize: Double {
        didSet { UserDefaults.standard.set(terminalFontSize, forKey: Keys.terminalFontSize) }
    }
    var terminalFontName: String {
        didSet { UserDefaults.standard.set(terminalFontName, forKey: Keys.terminalFontName) }
    }
    var terminalColorScheme: TerminalColorScheme {
        didSet { UserDefaults.standard.set(terminalColorScheme.rawValue, forKey: Keys.terminalColorScheme) }
    }
    var keepScreenAwakeDuringSession: Bool {
        didSet { UserDefaults.standard.set(keepScreenAwakeDuringSession, forKey: Keys.keepScreenAwakeDuringSession) }
    }
    var keepAliveEnabled: Bool {
        didSet { UserDefaults.standard.set(keepAliveEnabled, forKey: Keys.keepAliveEnabled) }
    }
    var keepAliveInterval: Int {
        didSet { UserDefaults.standard.set(keepAliveInterval, forKey: Keys.keepAliveInterval) }
    }
    var connectionTimeout: Int {
        didSet { UserDefaults.standard.set(connectionTimeout, forKey: Keys.connectionTimeout) }
    }
    var extraKeyIDs: [String] {
        didSet { UserDefaults.standard.set(extraKeyIDs, forKey: Keys.extraKeyIDs) }
    }
    var passphraseLifetime: PassphraseLifetime {
        didSet { UserDefaults.standard.set(passphraseLifetime.rawValue, forKey: Keys.passphraseLifetime) }
    }
    var idleTimeout: IdleTimeout {
        didSet { UserDefaults.standard.set(idleTimeout.rawValue, forKey: Keys.idleTimeout) }
    }
    var bellMode: BellMode {
        didSet { UserDefaults.standard.set(bellMode.rawValue, forKey: Keys.bellMode) }
    }
    var linkHandlingMode: LinkHandlingMode {
        didSet { UserDefaults.standard.set(linkHandlingMode.rawValue, forKey: Keys.linkHandlingMode) }
    }
    var syncMode: SyncMode {
        didSet { UserDefaults.standard.set(syncMode.rawValue, forKey: Keys.syncMode) }
    }

    static let minFontSize: Double = 6.0
    static let maxFontSize: Double = 32.0

    private static let preferredNamedFonts = [
        "Menlo",
        "SF Mono",
        "Monaco",
        "Courier",
        "Courier New",
    ]
    private static var cachedDetectedMonospacedFonts: [String]?

    static var availableFonts: [String] {
        let builtins = TerminalBuiltinFont.allCases.map(\.rawValue)
        let namedFonts = Array(
            Set(preferredNamedFonts + detectedMonospacedFonts())
        )
        .filter { UIFont(name: $0, size: 14) != nil }
        .sorted { fontDisplayName(for: $0).localizedCaseInsensitiveCompare(fontDisplayName(for: $1)) == .orderedAscending }

        return builtins + namedFonts.filter { !builtins.contains($0) }
    }

    static func fontDisplayName(for fontName: String) -> String {
        if let builtin = TerminalBuiltinFont(rawValue: fontName) {
            return builtin.displayName
        }
        return fontName
    }

    static func previewFont(named fontName: String, size: Double) -> Font {
        let resolvedSize = CGFloat(size)
        if let builtin = TerminalBuiltinFont(rawValue: fontName) {
            switch builtin {
            case .systemMonoRegular:
                return .system(size: resolvedSize, weight: .regular, design: .monospaced)
            case .systemMonoMedium:
                return .system(size: resolvedSize, weight: .medium, design: .monospaced)
            case .systemMonoSemibold:
                return .system(size: resolvedSize, weight: .semibold, design: .monospaced)
            }
        }
        return .custom(fontName, size: resolvedSize)
    }

    static func detectedMonospacedFonts() -> [String] {
        if let cachedDetectedMonospacedFonts {
            return cachedDetectedMonospacedFonts
        }

        let detected = UIFont.familyNames
            .flatMap(UIFont.fontNames(forFamilyName:))
            .filter(isMonospacedFont(named:))
        cachedDetectedMonospacedFonts = detected
        return detected
    }

    static func resetDetectedMonospacedFontsCacheForTesting() {
        cachedDetectedMonospacedFonts = nil
    }

    static func isMonospacedFont(named fontName: String) -> Bool {
        guard let font = UIFont(name: fontName, size: 14) else { return false }
        if font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) {
            return true
        }

        let lowered = fontName.lowercased()
        return lowered.contains("mono") || lowered.contains("code") || lowered.contains("courier") || lowered.contains("menlo")
    }

    private init() {
        let defaults = UserDefaults.standard
        self.terminalFontSize = defaults.object(forKey: Keys.terminalFontSize) as? Double ?? 14.0
        self.terminalFontName = defaults.string(forKey: Keys.terminalFontName) ?? "Menlo"
        let schemeRaw = defaults.string(forKey: Keys.terminalColorScheme) ?? TerminalColorScheme.whiteOnBlack.rawValue
        self.terminalColorScheme = TerminalColorScheme(rawValue: schemeRaw) ?? .whiteOnBlack
        self.keepScreenAwakeDuringSession = defaults.object(forKey: Keys.keepScreenAwakeDuringSession) as? Bool ?? false
        self.keepAliveEnabled = defaults.object(forKey: Keys.keepAliveEnabled) as? Bool ?? true
        self.keepAliveInterval = defaults.object(forKey: Keys.keepAliveInterval) as? Int ?? 30
        self.connectionTimeout = defaults.object(forKey: Keys.connectionTimeout) as? Int ?? 15
        self.extraKeyIDs = defaults.stringArray(forKey: Keys.extraKeyIDs) ?? ExtraKey.defaultKeys.map(\.rawValue)
        let passphraseRaw = defaults.string(forKey: Keys.passphraseLifetime) ?? PassphraseLifetime.fiveMinutes.rawValue
        self.passphraseLifetime = PassphraseLifetime(rawValue: passphraseRaw) ?? .fiveMinutes
        let idleTimeoutRaw = defaults.string(forKey: Keys.idleTimeout) ?? IdleTimeout.off.rawValue
        self.idleTimeout = IdleTimeout(rawValue: idleTimeoutRaw) ?? .off
        let bellModeRaw = defaults.string(forKey: Keys.bellMode) ?? BellMode.haptic.rawValue
        self.bellMode = BellMode(rawValue: bellModeRaw) ?? .haptic
        let linkHandlingRaw = defaults.string(forKey: Keys.linkHandlingMode) ?? LinkHandlingMode.automatic.rawValue
        self.linkHandlingMode = LinkHandlingMode(rawValue: linkHandlingRaw) ?? .automatic
        let syncModeRaw = defaults.string(forKey: Keys.syncMode) ?? SyncMode.defaultMode.rawValue
        self.syncMode = SyncMode(rawValue: syncModeRaw) ?? SyncMode.defaultMode
    }

    func resetToDefaults() {
        terminalFontSize = 14.0
        terminalFontName = "Menlo"
        terminalColorScheme = .whiteOnBlack
        keepScreenAwakeDuringSession = false
        keepAliveEnabled = true
        keepAliveInterval = 30
        connectionTimeout = 15
        extraKeyIDs = ExtraKey.defaultKeys.map(\.rawValue)
        passphraseLifetime = .fiveMinutes
        idleTimeout = .off
        bellMode = .haptic
        linkHandlingMode = .automatic
        syncMode = SyncMode.defaultMode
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

struct SettingsView: View {
    @Bindable private var settings = AppSettings.shared
    @Environment(\.modelContext) private var modelContext
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @AppStorage("missingLocalSecretsCount") private var missingLocalSecretsCount = 0
    @State private var fontSize: Double
    @State private var showingWipeConfirmation = false
    @State private var wipeErrorMessage: String?
    @State private var wipeSuccess = false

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
            Section("Terminal") {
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
                            .font(.caption)
                    } maximumValueLabel: {
                        Text("\(Int(AppSettings.maxFontSize))")
                            .font(.caption)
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
                        title: "Color Scheme",
                        subtitle: settings.terminalColorScheme.displayName
                    )
                }
                .accessibilityIdentifier("settings.colorScheme")

                Toggle("Keep Screen Awake During Session", isOn: $settings.keepScreenAwakeDuringSession)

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
            }

            Section("Connection") {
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

                Picker("Idle Session Timeout", selection: $settings.idleTimeout) {
                    ForEach(IdleTimeout.allCases) { timeout in
                        Text(timeout.displayName).tag(timeout)
                    }
                }
            }

            Section("Security") {
                NavigationLink {
                    AppLockSettingsView()
                } label: {
                    SettingsFeatureRow(
                        title: "App Lock",
                        subtitle: AppLockCoordinator.shared.isEnabled ? "Enabled" : "Off"
                    )
                }
            }

            Section("Data") {
                Toggle("Sync with iCloud", isOn: syncToICloudBinding)

                NavigationLink {
                    ServerTransferView()
                } label: {
                    SettingsFeatureRow(
                        title: "Server Transfer",
                        subtitle: "Export or import your setup"
                    )
                }
            }

            Section("Subscription") {
                switch subscriptionManager.status {
                case .active:
                    LabeledContent("Status") { Text("Active") }

                case .trial(let endDate):
                    LabeledContent("Status") { Text("Trial") }
                    LabeledContent("Ends On") {
                        Text(endDate, format: .dateTime.month().day().year())
                            .foregroundStyle(.secondary)
                    }

                case .inactive:
                    LabeledContent("Status") { Text("Inactive") }
                }

                if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                    Link("Manage Subscription", destination: url)
                }

                Button("Restore Purchases") {
                    Task {
                        await subscriptionManager.restorePurchases()
                    }
                }
            }

            Section("Diagnostics") {
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFeatureRow(
                            title: "Diagnostics",
                            subtitle: "Reports, logs, and connection detail"
                        )
                        if missingLocalSecretsCount > 0 {
                            Text("\(missingLocalSecretsCount) credential issue\(missingLocalSecretsCount == 1 ? "" : "s")")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .accessibilityIdentifier("settings.diagnostics")
                .accessibilityLabel("Diagnostics")

                if missingLocalSecretsCount > 0 {
                    Text("Some synced credentials need to be re-imported on this device before those servers or keys will work.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Legal & Support") {
                if let contactURL = URL(string: "mailto:contact+termex@magrathean.uk") {
                    Link("Contact Developer", destination: contactURL)
                }
                if let termsURL = URL(string: "https://magrathean.uk/apps/termex/terms") {
                    Link("Terms of Service", destination: termsURL)
                }
                if let privacyURL = URL(string: "https://magrathean.uk/apps/termex/privacy") {
                    Link("Privacy Policy", destination: privacyURL)
                }
            }

            Section("About") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(
                        "v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1")
                    )
                    .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Reset to Defaults") {
                    settings.resetToDefaults()
                    fontSize = 14.0
                }
                .foregroundStyle(.red)

                Button("Wipe All App Data", role: .destructive) {
                    showingWipeConfirmation = true
                }
            }

        }
        .navigationTitle("Settings")
        .alert(
            "Wipe All App Data?",
            isPresented: $showingWipeConfirmation
        ) {
            Button("Wipe Everything", role: .destructive) {
                wipeAllAppData()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will delete all servers, keys, certificates, known hosts, snippets, workspaces, and secure credentials. This cannot be undone.")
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

    private var terminalPreviewCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Terminal Preview")
                        .font(.headline)
                    Text(settings.terminalColorScheme.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Text(settings.terminalColorScheme.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }

            Text("AaBbCc 123 ~!@#")
                .font(AppSettings.previewFont(named: settings.terminalFontName, size: fontSize))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color(uiColor: settings.terminalColorScheme.backgroundColor))
                .foregroundStyle(Color(uiColor: settings.terminalColorScheme.foregroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(.vertical, 4)
    }

    private func wipeAllAppData() {
        do {
            // Disable demo mode first to prevent demo-data reseeding while the UI transitions.
            subscriptionManager.isDemoMode = false
            KeyUnlockCache.shared.clearAll()
            SessionStore.shared.removeAll()

            let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            let keys = try modelContext.fetch(FetchDescriptor<KeyRecord>())
            let certificates = try modelContext.fetch(FetchDescriptor<CertificateRecord>())
            let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHostRecord>())
            let workplaces = try modelContext.fetch(FetchDescriptor<Workplace>())
            let snippets = try modelContext.fetch(FetchDescriptor<Snippet>())

            var secureIDs = Set<String>()
            secureIDs.formUnion(servers.compactMap(\.passwordKeychainID))
            secureIDs.formUnion(keys.map(\.keychainID))
            secureIDs.formUnion(keys.compactMap(\.passphraseKeychainID))

            for id in secureIDs {
                LocalSecureStore.delete(id: id)
            }
            LocalSecureStore.deleteAll()

            for item in servers { modelContext.delete(item) }
            for item in keys { modelContext.delete(item) }
            for item in certificates { modelContext.delete(item) }
            for item in knownHosts { modelContext.delete(item) }
            for item in workplaces { modelContext.delete(item) }
            for item in snippets { modelContext.delete(item) }
            try modelContext.save()

            ConfigStore.clearBookmark()

            if let bundleID = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
                UserDefaults.standard.synchronize()
            }

            settings.resetToDefaults()
            fontSize = settings.terminalFontSize

            UserDefaults.standard.set(false, forKey: "hasCompletedOnboarding")
            UserDefaults.standard.set(false, forKey: SubscriptionManager.demoModeDefaultsKey)
            UserDefaults.standard.set(false, forKey: SubscriptionManager.legacyDemoModeDefaultsKey)
            AppLockCoordinator.shared.isEnabled = false

            Task {
                await subscriptionManager.updateSubscriptionStatus()
            }
        } catch {
            wipeErrorMessage = "Unable to wipe app data: \(error.localizedDescription)"
        }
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
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
