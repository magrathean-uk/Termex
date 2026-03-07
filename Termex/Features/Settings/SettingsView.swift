import Combine
import SwiftData
import SwiftUI
import UIKit

final class AppSettings: ObservableObject, @unchecked Sendable {
    static let shared = AppSettings()

    @Published var terminalFontSize: Double {
        didSet { UserDefaults.standard.set(terminalFontSize, forKey: "terminalFontSize") }
    }
    @Published var terminalFontName: String {
        didSet { UserDefaults.standard.set(terminalFontName, forKey: "terminalFontName") }
    }
    @Published var terminalColorScheme: TerminalColorScheme {
        didSet { UserDefaults.standard.set(terminalColorScheme.rawValue, forKey: "terminalColorScheme") }
    }
    @Published var keepAliveEnabled: Bool {
        didSet { UserDefaults.standard.set(keepAliveEnabled, forKey: "keepAliveEnabled") }
    }
    @Published var keepAliveInterval: Int {
        didSet { UserDefaults.standard.set(keepAliveInterval, forKey: "keepAliveInterval") }
    }
    @Published var extraKeyIDs: [String] {
        didSet { UserDefaults.standard.set(extraKeyIDs, forKey: "extraKeyIDs") }
    }

    static let minFontSize: Double = 6.0
    static let maxFontSize: Double = 32.0

    static let availableFonts: [String] = [
        "Menlo",
        "Courier",
        "Courier New",
        "SF Mono",
        "Monaco",
    ]

    private init() {
        self.terminalFontSize =
            UserDefaults.standard.object(forKey: "terminalFontSize") as? Double ?? 14.0
        self.terminalFontName = UserDefaults.standard.string(forKey: "terminalFontName") ?? "Menlo"
        let schemeRaw = UserDefaults.standard.string(forKey: "terminalColorScheme") ?? TerminalColorScheme.whiteOnBlack.rawValue
        self.terminalColorScheme = TerminalColorScheme(rawValue: schemeRaw) ?? .whiteOnBlack
        self.keepAliveEnabled = UserDefaults.standard.object(forKey: "keepAliveEnabled") as? Bool ?? true
        self.keepAliveInterval = UserDefaults.standard.object(forKey: "keepAliveInterval") as? Int ?? 30
        self.extraKeyIDs = UserDefaults.standard.stringArray(forKey: "extraKeyIDs") ?? ExtraKey.defaultKeys.map(\.rawValue)
    }

    func resetToDefaults() {
        terminalFontSize = 14.0
        terminalFontName = "Menlo"
        terminalColorScheme = .whiteOnBlack
        keepAliveEnabled = true
        keepAliveInterval = 30
        extraKeyIDs = ExtraKey.defaultKeys.map(\.rawValue)
    }
}

enum TerminalColorScheme: String, CaseIterable, Identifiable {
    case greenOnBlack
    case whiteOnBlack
    case amberOnBlack

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .greenOnBlack: return "Green on Black"
        case .whiteOnBlack: return "White on Black"
        case .amberOnBlack: return "Amber on Black"
        }
    }

    var foregroundColor: UIColor {
        switch self {
        case .greenOnBlack: return UIColor(red: 0.2, green: 0.9, blue: 0.4, alpha: 1.0)
        case .whiteOnBlack: return .white
        case .amberOnBlack: return UIColor(red: 1.0, green: 0.75, blue: 0.0, alpha: 1.0)
        }
    }

    var backgroundColor: UIColor {
        .black // Always dark for visibility
    }
}

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.modelContext) private var modelContext
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var fontSize: Double
    @State private var showingWipeConfirmation = false
    @State private var wipeErrorMessage: String?
    @State private var wipeSuccess = false

    init() {
        _fontSize = State(initialValue: AppSettings.shared.terminalFontSize)
    }

    var body: some View {
        Form {
            Section("Terminal") {
                // Preview — always visible at top
                Text("AaBbCc 123 ~!@#")
                    .font(.custom(settings.terminalFontName, size: fontSize))
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: settings.terminalColorScheme.backgroundColor))
                    .foregroundStyle(Color(uiColor: settings.terminalColorScheme.foregroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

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
                        Text(font)
                            .font(.custom(font, size: 14))
                            .tag(font)
                    }
                }

                NavigationLink("Color Scheme") {
                    ColorSchemePickerView()
                }

                NavigationLink("Extra Keys") {
                    ExtraKeysSettingsView()
                }
            }

            Section("Connection") {
                Toggle("Keep-Alive", isOn: $settings.keepAliveEnabled)

                if settings.keepAliveEnabled {
                    Picker("Interval", selection: $settings.keepAliveInterval) {
                        Text("15 seconds").tag(15)
                        Text("30 seconds").tag(30)
                        Text("60 seconds").tag(60)
                        Text("120 seconds").tag(120)
                    }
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

            Section("Legal & Support") {
                Link(
                    "Contact Developer",
                    destination: URL(string: "mailto:contact+termex@magrathean.uk")!)
                Link(
                    "Terms of Service",
                    destination: URL(string: "https://magrathean.uk/apps/termex/terms")!)
                Link(
                    "Privacy Policy",
                    destination: URL(string: "https://magrathean.uk/apps/termex/privacy")!)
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

            Section {
                Button(role: .destructive) {
                    showingWipeConfirmation = true
                } label: {
                    Text("Wipe All App Data")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Text(
                    "Deletes all servers, keys, certificates, known hosts, snippets, workspaces, secure credentials, and onboarding state."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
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

    private func wipeAllAppData() {
        do {
            // Disable demo mode first to prevent demo-data reseeding while the UI transitions.
            subscriptionManager.isDemoMode = false
            KeyUnlockCache.shared.clearAll()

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

            Task {
                await subscriptionManager.updateSubscriptionStatus()
            }
        } catch {
            wipeErrorMessage = "Unable to wipe app data: \(error.localizedDescription)"
        }
    }
}
