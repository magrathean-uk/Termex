import SwiftUI
import UIKit

struct ColorSchemePickerView: View {
    private var settings = AppSettings.shared

    var body: some View {
        List {
            ForEach(TerminalThemeGroup.allCases) { group in
                Section(group.displayName) {
                    ForEach(groupedSchemes[group, default: []], id: \.rawValue) { scheme in
                        themeRow(for: scheme)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Colour Scheme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var groupedSchemes: [TerminalThemeGroup: [TerminalColorScheme]] {
        Dictionary(grouping: TerminalColorScheme.allCases, by: \.group)
    }

    private func themeRow(for scheme: TerminalColorScheme) -> some View {
        Button {
            settings.terminalColorScheme = scheme
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(scheme.displayName)
                            .font(TermexDesign.Typography.rowTitle)
                            .foregroundStyle(.primary)
                        Text(scheme.detail)
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if settings.terminalColorScheme == scheme {
                        Image(systemName: "checkmark")
                            .fontWeight(.semibold)
                            .foregroundStyle(.tint)
                    }
                }

                HStack(spacing: 6) {
                    ForEach(Array(scheme.swatches.enumerated()), id: \.offset) { entry in
                        Circle()
                            .fill(Color(uiColor: entry.element))
                            .frame(width: 14, height: 14)
                    }
                }

                // Terminal sample in the theme's own colours; this is terminal rendering, not chrome.
                Text("ssh prod && tmux attach -t work")
                    .font(AppSettings.previewFont(named: settings.terminalFontName, size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: scheme.backgroundColor), in: .rect(cornerRadius: TermexDesign.Radius.field, style: .continuous))
                    .foregroundStyle(Color(uiColor: scheme.foregroundColor))
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("settings.theme.\(scheme.rawValue)")
    }
}
