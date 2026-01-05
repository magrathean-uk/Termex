import Foundation
import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @AppStorage(SettingsDefaults.themeIDKey) private var selectedThemeID = ThemeCatalog.defaultThemeID.uuidString
    @AppStorage(SettingsDefaults.keepDisplayOnKey) private var keepDisplayOn = false
    @AppStorage(SettingsDefaults.appAppearanceKey) private var appAppearance = "system"

    @State private var themes: [ThemeRecord] = []

    var body: some View {
        NavigationStack {
            ZStack {
                ColorTokens.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                        appearanceSection
                        KeysView()
                        ConnectionKeeperView()
                        securitySection
                        configSection
                        aboutSection
                    }
                    .padding(.horizontal, DesignTokens.spacing[3])
                    .padding(.top, DesignTokens.spacing[4])
                    .padding(.bottom, DesignTokens.spacing[5])
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .task {
            themes = (try? modelContext.fetch(FetchDescriptor<ThemeRecord>())) ?? ThemeCatalog.presets
            if !themes.contains(where: { $0.id.uuidString == selectedThemeID }),
               let fallback = themes.first {
                selectedThemeID = fallback.id.uuidString
            }
        }
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Appearance")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    // Dark Mode Switch
                    HStack(spacing: DesignTokens.spacing[2]) {
                        Image(systemName: appearanceIcon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(ColorTokens.accent)
                            .frame(width: 24, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Theme")
                                .font(.bodySemibold)
                                .foregroundStyle(ColorTokens.textPrimary)
                        }

                        Spacer()

                        Picker("", selection: $appAppearance) {
                            Text("System").tag("system")
                            Text("Light").tag("light")
                            Text("Dark").tag("dark")
                        }
                        .pickerStyle(.menu)
                        .tint(ColorTokens.textSecondary)
                        .labelsHidden()
                    }
                    .padding(.vertical, DesignTokens.spacing[1])

                    SettingsRowDivider()

                    NavigationLink {
                        ThemeSelectionView()
                    } label: {
                        SettingsRowLabel(
                            icon: "paintpalette",
                            title: "Terminal Theme",
                            subtitle: selectedThemeName,
                            showsChevron: true
                        )
                        .padding(.vertical, DesignTokens.spacing[1])
                    }
                    .buttonStyle(.plain)

                    SettingsRowDivider()

                    SettingsToggleRow(
                        icon: "sun.max",
                        title: "Keep Display On",
                        subtitle: "Prevent sleep while connected",
                        isOn: $keepDisplayOn
                    )
                    .padding(.vertical, DesignTokens.spacing[1])
                }
            }
        }
    }

    private var appearanceIcon: String {
        switch appAppearance {
        case "light": return "sun.min"
        case "dark": return "moon"
        default: return "circle.lefthalf.filled"
        }
    }

    private var selectedThemeName: String {
        if let theme = themes.first(where: { $0.id.uuidString == selectedThemeID }) {
            return theme.name
        }
        if let preset = ThemeCatalog.presets.first(where: { $0.id.uuidString == selectedThemeID }) {
            return preset.name
        }
        return ThemeCatalog.presets.first?.name ?? "Default"
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "About")
            InsetGroupedSection {
                SettingsRowLabel(
                    icon: "info.circle",
                    title: "Termex",
                    subtitle: appVersionText,
                    trailingText: nil,
                    showsChevron: false
                )
                .padding(.vertical, DesignTokens.spacing[1])
            }
        }
    }

    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "Version \(version) (\(build))"
    }

    private var securitySection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Security")
            InsetGroupedSection {
                NavigationLink {
                    KnownHostsView()
                } label: {
                    SettingsRowLabel(
                        icon: "lock.shield",
                        title: "Known Hosts",
                        subtitle: "Review trusted host keys",
                        trailingText: nil,
                        showsChevron: true
                    )
                    .padding(.vertical, DesignTokens.spacing[1])
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                NavigationLink {
                    AgentForwardingSettingsView()
                } label: {
                    SettingsRowLabel(
                        icon: "key.horizontal",
                        title: "Agent Forwarding",
                        subtitle: agentForwardingSubtitle,
                        trailingText: nil,
                        showsChevron: true
                    )
                    .padding(.vertical, DesignTokens.spacing[1])
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var agentForwardingSubtitle: String {
        let count = SettingsDefaults.agentForwardingKeyIDs.count
        if count == 0 {
            return "Uses session key or select keys"
        }
        return count == 1 ? "1 key selected" : "\(count) keys selected"
    }

    private var configSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "SSH Config")
            InsetGroupedSection {
                NavigationLink {
                    SSHConfigHostsView()
                } label: {
                    SettingsRowLabel(
                        icon: "tray.full",
                        title: "Import & Inspect",
                        subtitle: "Parse ssh_config and resolve hosts",
                        trailingText: nil,
                        showsChevron: true
                    )
                    .padding(.vertical, DesignTokens.spacing[1])
                }
                .buttonStyle(.plain)
            }
        }
    }
}
