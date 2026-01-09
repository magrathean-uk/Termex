import Combine
import SwiftUI

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var terminalFontSize: Double {
        didSet { UserDefaults.standard.set(terminalFontSize, forKey: "terminalFontSize") }
    }
    @Published var terminalFontName: String {
        didSet { UserDefaults.standard.set(terminalFontName, forKey: "terminalFontName") }
    }

    static let minFontSize: Double = 8.0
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
    }
}

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var fontSize: Double

    init() {
        _fontSize = State(initialValue: AppSettings.shared.terminalFontSize)
    }

    var body: some View {
        @Bindable var bindableSubscription = subscriptionManager
        Form {
            #if DEBUG
                Section("Development") {
                    Toggle("Bypass Subscription", isOn: $bindableSubscription.debugBypassEnabled)
                        .tint(.orange)
                    Text("Debug only – bypasses payment requirement")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            #endif

            Section("Terminal") {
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
                            .tag(font)
                    }
                }

                // Preview
                Text("AaBbCc 123 ~!@#")
                    .font(.custom(settings.terminalFontName, size: fontSize))
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .foregroundStyle(.green)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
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

                HStack {
                    Text("Build")
                    Spacer()
                    Text(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Reset to Defaults") {
                    settings.terminalFontSize = 14.0
                    settings.terminalFontName = "Menlo"
                    fontSize = 14.0
                }
                .foregroundStyle(.red)
            }
        }
        .navigationTitle("Settings")
    }
}
