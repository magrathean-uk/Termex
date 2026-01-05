import Foundation
import SwiftUI
import SwiftData

struct ThemeSelectionView: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage(SettingsDefaults.themeIDKey) private var selectedThemeID = ThemeCatalog.defaultThemeID.uuidString

    @State private var themes: [ThemeRecord] = []
    @State private var showingThemeAlert = false
    @State private var themeAlertMessage = ""

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    previewSection
                    themeListSection
                    themeActions
                }
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.top, DesignTokens.spacing[4])
                .padding(.bottom, DesignTokens.spacing[5])
            }
        }
        .navigationTitle("Themes")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Not Available Yet", isPresented: $showingThemeAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(themeAlertMessage)
        }
        .task {
            themes = (try? modelContext.fetch(FetchDescriptor<ThemeRecord>())) ?? ThemeCatalog.presets
            if !themes.contains(where: { $0.id.uuidString == selectedThemeID }),
               let fallback = themes.first {
                selectedThemeID = fallback.id.uuidString
            }
        }
    }

    private var previewSection: some View {
        let previewTheme = selectedTheme ?? themes.first

        return VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Preview")
            SurfaceCard {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
                    Text(previewTheme?.name ?? "Theme Preview")
                        .font(.bodySemibold)
                        .foregroundStyle(ColorTokens.textPrimary)
                    ThemePreviewStrip(colors: previewTheme?.ansiPaletteHex ?? ThemeRecord.defaultANSIPaletteHex)
                }
            }
        }
    }

    private var themeListSection: some View {
        let compatibleThemes = ThemeCatalog.macOSCompatibleThemes(from: themes)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        return VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Themes")
            if compatibleThemes.isEmpty {
                SurfaceCard {
                    Text("No macOS themes available.")
                        .font(.footnote)
                        .foregroundStyle(ColorTokens.textSecondary)
                }
            } else {
                InsetGroupedSection {
                    VStack(spacing: 0) {
                        ForEach(Array(compatibleThemes.enumerated()), id: \.element.id) { index, theme in
                            Button {
                                selectedThemeID = theme.id.uuidString
                            } label: {
                                HStack(spacing: DesignTokens.spacing[2]) {
                                    Circle()
                                        .fill(Color(hex: theme.foregroundHex))
                                        .frame(width: 10, height: 10)
                                    Text(theme.name)
                                        .font(.bodySemibold)
                                        .foregroundStyle(ColorTokens.textPrimary)
                                    Spacer()
                                    if theme.id.uuidString == selectedThemeID {
                                        Image(systemName: "checkmark")
                                            .font(.captionSemibold)
                                            .foregroundStyle(ColorTokens.accent)
                                    }
                                }
                                .padding(.vertical, DesignTokens.spacing[1])
                            }
                            .buttonStyle(.plain)

                            if index < compatibleThemes.count - 1 {
                                SettingsRowDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private var themeActions: some View {
        VStack(spacing: DesignTokens.spacing[2]) {
            PrimaryActionCard(action: {
                themeAlertMessage = "Custom theme editing is coming soon."
                showingThemeAlert = true
            }) {
                HStack(spacing: DesignTokens.spacing[2]) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ColorTokens.accent)
                    Text("New Theme")
                        .font(.bodySemibold)
                        .foregroundStyle(ColorTokens.textPrimary)
                    Spacer()
                }
            }

            PrimaryActionCard(action: {
                themeAlertMessage = "Theme import will be available in a future update."
                showingThemeAlert = true
            }) {
                HStack(spacing: DesignTokens.spacing[2]) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.title3)
                        .foregroundStyle(ColorTokens.accent)
                    Text("Import Theme...")
                        .font(.bodySemibold)
                        .foregroundStyle(ColorTokens.textPrimary)
                    Spacer()
                }
            }
        }
    }

    private var selectedTheme: ThemeRecord? {
        themes.first(where: { $0.id.uuidString == selectedThemeID })
    }
}

struct ThemePreviewStrip: View {
    let colors: [String]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(colors.prefix(8).enumerated()), id: \.offset) { _, hex in
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: hex))
                    .frame(height: 12)
            }
        }
    }
}
