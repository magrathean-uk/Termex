import SwiftUI
import UIKit

struct ColorSchemePickerView: View {
    private var settings = AppSettings.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(TerminalThemeGroup.allCases) { group in
                    VStack(alignment: .leading, spacing: 14) {
                        Text(group.displayName)
                            .font(TermexDesign.Typography.rowTitle)
                            .padding(.horizontal, 18)

                        VStack(spacing: 16) {
                            ForEach(groupedSchemes[group, default: []], id: \.rawValue) { scheme in
                                themeCard(for: scheme)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Color Scheme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var groupedSchemes: [TerminalThemeGroup: [TerminalColorScheme]] {
        Dictionary(grouping: TerminalColorScheme.allCases, by: \.group)
    }

    private func themeCard(for scheme: TerminalColorScheme) -> some View {
        Button {
            settings.terminalColorScheme = scheme
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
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
                            .font(.system(size: TermexDesign.Icon.toolbar, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                HStack(spacing: 8) {
                    ForEach(Array(scheme.swatches.enumerated()), id: \.offset) { entry in
                        Circle()
                            .fill(Color(uiColor: entry.element))
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 1))
                    }
                }

                Text("ssh prod && tmux attach -t work")
                    .font(AppSettings.previewFont(named: settings.terminalFontName, size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color(uiColor: scheme.backgroundColor))
                    .foregroundStyle(Color(uiColor: scheme.foregroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.field, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TermexDesign.Radius.field, style: .continuous)
                            .stroke(Color(uiColor: scheme.chromeBorderColor), lineWidth: 1)
                    )
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                    .stroke(
                        settings.terminalColorScheme == scheme ? Color.accentColor.opacity(0.35) : Color(.separator).opacity(0.18),
                        lineWidth: 1
                    )
            )
            .padding(.horizontal, 18)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.theme.\(scheme.rawValue)")
    }
}
