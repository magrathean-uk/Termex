import SwiftUI
import UIKit

struct ColorSchemePickerView: View {
    private var settings = AppSettings.shared

    var body: some View {
        List {
            ForEach(TerminalColorScheme.allCases, id: \.rawValue) { scheme in
                Button {
                    settings.terminalColorScheme = scheme
                } label: {
                    HStack(spacing: 16) {
                        // Preview swatch
                        Text("AaBbCc 123 ~!@")
                            .font(AppSettings.previewFont(named: settings.terminalFontName, size: 13))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: scheme.backgroundColor))
                            .foregroundStyle(Color(uiColor: scheme.foregroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                        Text(scheme.displayName)
                            .foregroundStyle(.primary)

                        Spacer()

                        if settings.terminalColorScheme == scheme {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle("Color Scheme")
        .navigationBarTitleDisplayMode(.inline)
    }
}
