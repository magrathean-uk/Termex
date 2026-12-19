import CoreText
import SwiftUI
import TerminalKit
import UIKit

extension Color {
    init(terminalRGB rgb: TerminalRGB) {
        self.init(
            .sRGB,
            red: Double(rgb.red) / 255,
            green: Double(rgb.green) / 255,
            blue: Double(rgb.blue) / 255,
            opacity: 1
        )
    }
}

/// The states the preview shows, with the exact colours the terminal surface draws them in.
enum TerminalPreviewSample {
    struct State {
        let name: String
        let foreground: TerminalRGB
        let background: TerminalRGB
    }

    /// Width of the longest sample line (the state row).
    static let columns = 41
    static let rows = 4

    static func stateColours(for scheme: TerminalColorScheme) -> [State] {
        let palette = scheme.terminalPalette
        let foreground = scheme.foregroundRGB
        let background = scheme.backgroundRGB
        return [
            State(name: "normal", foreground: palette.ansi[2], background: background),
            State(name: "bright", foreground: palette.ansi[10], background: background),
            State(name: "faint", foreground: foreground.faint(over: background), background: background),
            // Reverse video swaps the default pair.
            State(name: "inverse", foreground: background, background: foreground),
            State(name: "cursor", foreground: palette.cursorText, background: palette.cursor),
            State(name: "select", foreground: palette.selectionForeground, background: palette.selectionBackground),
        ]
    }
}

/// A static rendering of a small terminal screen using the same font resolution, cell metrics
/// and palette as the terminal surface.
struct TerminalPreviewSampleView: View {
    let scheme: TerminalColorScheme
    let fontName: String
    let fontSize: Double

    private var resolution: TerminalFontResolution {
        TerminalFontResolution.resolve(name: fontName, size: CGFloat(fontSize))
    }

    var body: some View {
        let resolution = resolution
        let cell = resolution.cellSize
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(sample(font: resolution.font))
                    .lineSpacing(0)
                    .fixedSize()
                    .padding(14)
            }
            .background(
                Color(uiColor: scheme.backgroundColor),
                in: .rect(cornerRadius: TermexDesign.Radius.field, style: .continuous)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Terminal sample showing normal, bright, faint, inverse, cursor and selected text")
            .accessibilityIdentifier("settings.terminalPreview.sample")

            Text(resolution.summary)
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.terminalPreview.font")
            Text(String(
                format: "%ld × %ld cells, each %.1f × %.1f pt",
                TerminalPreviewSample.columns, TerminalPreviewSample.rows, cell.width, cell.height
            ))
            .font(TermexDesign.Typography.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func sample(font: UIFont) -> AttributedString {
        let palette = scheme.terminalPalette
        let foreground = scheme.foregroundRGB
        let background = scheme.backgroundRGB
        let swiftUIFont = Font(font as CTFont)

        var output = AttributedString()
        func run(_ text: String, _ fg: TerminalRGB, _ bg: TerminalRGB? = nil) {
            var piece = AttributedString(text)
            piece.font = swiftUIFont
            piece.foregroundColor = Color(terminalRGB: fg)
            if let bg { piece.backgroundColor = Color(terminalRGB: bg) }
            output += piece
        }

        run("$ ls -la", foreground)
        run("\n", foreground)
        for (index, state) in TerminalPreviewSample.stateColours(for: scheme).enumerated() {
            if index > 0 { run(" ", foreground) }
            run(state.name, state.foreground, state.background == background ? nil : state.background)
        }
        run("\n", foreground)
        for index in 0..<16 {
            run(String(index, radix: 16, uppercase: true), palette.ansi[index])
        }
        run(" ansi 0-F", foreground.faint(over: background))
        run("\n", foreground)
        run("$ ", foreground)
        run(" ", palette.cursorText, palette.cursor)
        return output
    }
}
