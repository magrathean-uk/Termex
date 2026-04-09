import SwiftUI
import UIKit

struct ColorSchemePickerView: View {
    private var settings = AppSettings.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(TerminalColorScheme.allCases, id: \.rawValue) { scheme in
                    Button {
                        settings.terminalColorScheme = scheme
                    } label: {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(scheme.displayName)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(scheme == .whiteOnBlack ? "Classic focused terminal look." : "Bright, paper-like shell view.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if settings.terminalColorScheme == scheme {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }

                            Text("AaBbCc 123 ~!@")
                                .font(AppSettings.previewFont(named: settings.terminalFontName, size: 14))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(Color(uiColor: scheme.backgroundColor))
                                .foregroundStyle(Color(uiColor: scheme.foregroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(
                                    settings.terminalColorScheme == scheme ? Color.accentColor.opacity(0.35) : Color(.separator).opacity(0.18),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Color Scheme")
        .navigationBarTitleDisplayMode(.inline)
    }
}
