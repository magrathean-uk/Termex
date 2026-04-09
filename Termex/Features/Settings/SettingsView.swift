import SwiftData
import SwiftUI
import TerminalKit
import UIKit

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
        "Courier",
        "Courier New",
        "SF Mono",
        "Monaco",
    ]

    static var availableFonts: [String] {
        let builtins = TerminalBuiltinFont.allCases.map(\.rawValue)
        let namedFonts = preferredNamedFonts.filter { UIFont(name: $0, size: 14) != nil }
        return builtins + namedFonts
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

    private init() {
        let defaults = UserDefaults.standard
        self.terminalFontSize = defaults.object(forKey: Keys.terminalFontSize) as? Double ?? 14.0
        self.terminalFontName = defaults.string(forKey: Keys.terminalFontName) ?? "Menlo"
        let schemeRaw = defaults.string(forKey: Keys.terminalColorScheme) ?? TerminalColorScheme.whiteOnBlack.rawValue
        self.terminalColorScheme = TerminalColorScheme(rawValue: schemeRaw) ?? .whiteOnBlack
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

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .whiteOnBlack: return "White on Black"
        case .blackOnWhite: return "Black on White"
        }
    }

    var foregroundColor: UIColor {
        switch self {
        case .whiteOnBlack: return .white
        case .blackOnWhite: return .black
        }
    }

    var backgroundColor: UIColor {
        switch self {
        case .whiteOnBlack:
            return .black
        case .blackOnWhite:
            return .white
        }
    }

    var chromeBackgroundColor: UIColor {
        switch self {
        case .whiteOnBlack:
            return .black
        case .blackOnWhite:
            return UIColor(white: 0.97, alpha: 1)
        }
    }

    var chromeForegroundColor: UIColor {
        foregroundColor
    }

    var chromeSecondaryColor: UIColor {
        switch self {
        case .whiteOnBlack:
            return UIColor.white.withAlphaComponent(0.62)
        case .blackOnWhite:
            return UIColor.black.withAlphaComponent(0.58)
        }
    }

    var chromeElevatedColor: UIColor {
        switch self {
        case .whiteOnBlack:
            return UIColor.white.withAlphaComponent(0.08)
        case .blackOnWhite:
            return UIColor.black.withAlphaComponent(0.06)
        }
    }

    var chromeBorderColor: UIColor {
        switch self {
        case .whiteOnBlack:
            return UIColor.white.withAlphaComponent(0.1)
        case .blackOnWhite:
            return UIColor.black.withAlphaComponent(0.1)
        }
    }

    var chromeOverlayColor: UIColor {
        switch self {
        case .whiteOnBlack:
            return UIColor.black.withAlphaComponent(0.76)
        case .blackOnWhite:
            return UIColor.white.withAlphaComponent(0.92)
        }
    }

    var preferredChromeColorScheme: ColorScheme {
        switch self {
        case .whiteOnBlack:
            return .dark
        case .blackOnWhite:
            return .light
        }
    }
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
                        icon: "circle.lefthalf.filled",
                        title: "Color Scheme",
                        subtitle: settings.terminalColorScheme.displayName
                    )
                }

                NavigationLink {
                    ExtraKeysSettingsView()
                } label: {
                    SettingsFeatureRow(
                        icon: "keyboard",
                        title: "Extra Keys",
                        subtitle: "\(settings.extraKeyIDs.count) enabled"
                    )
                }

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
                        icon: "faceid",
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
                        icon: "square.and.arrow.up.on.square",
                        title: "Server Transfer",
                        subtitle: "Export or import your setup"
                    )
                }

                Button(role: .destructive) {
                    showingWipeConfirmation = true
                } label: {
                    Text("Wipe All App Data")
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
                            icon: "stethoscope",
                            title: "Diagnostics",
                            subtitle: "Reports, logs, and connection detail"
                        )
                        if missingLocalSecretsCount > 0 {
                            Text("\(missingLocalSecretsCount) credential issue\(missingLocalSecretsCount == 1 ? "" : "s")")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.orange)
                                .padding(.leading, 30)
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
                        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
                            ?? "1.0"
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
                    Text("Keep the shell readable and the chrome coherent.")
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
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(.primary)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
