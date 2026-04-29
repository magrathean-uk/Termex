import SwiftUI
import TerminalKit

struct DemoTerminalView: View {
    @Environment(\.dismiss) private var dismiss
    private var settings = AppSettings.shared
    @State private var terminalController = TerminalController()
    @State private var modifierState = TerminalInputModifierState()
    @State private var didSeed = false
    @State private var currentCommand = ""
    @State private var ignoreNextLineFeed = false

    private let prompt = "$ "
    private let supportedCommands: Set<String> = ["help", "status", "version"]
    private var theme: TerminalColorScheme { settings.terminalColorScheme }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                TerminalEmulatorView(
                    controller: terminalController,
                    fontName: settings.terminalFontName,
                    fontSize: CGFloat(settings.terminalFontSize),
                    foregroundColor: settings.terminalColorScheme.foregroundColor,
                    backgroundColor: settings.terminalColorScheme.backgroundColor,
                    rendererBackend: settings.terminalRenderingBackend,
                    onInput: handleTerminalInput,
                    onResize: { _, _ in }
                )
                .background(Color(settings.terminalColorScheme.backgroundColor))
                .highPriorityGesture(
                    TapGesture(count: 2)
                        .exclusively(before: TapGesture())
                        .onEnded { value in
                            switch value {
                            case .first:
                                settings.terminalFontSize = 14
                            case .second:
                                focusTerminalKeyboard()
                            }
                        }
                )

                VStack {
                    Text("Demo Mode - no live connection")
                        .font(.footnote)
                        .padding(8)
                        .background(Color(uiColor: theme.chromeOverlayColor))
                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Spacer()
                }
                .padding()
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .accessibilityIdentifier("demoTerminal.screen")
            .accessibilityValue(terminalController.isKeyboardFocused ? "focused" : "unfocused")

            ExtraKeysView(
                ctrlMode: modifierState.ctrlMode,
                altMode: modifierState.altMode,
                onHideKeyboard: { terminalController.resignFirstResponder() }
            ) { key, lock in
                handleExtraKey(key, lock: lock)
            }
        }
        .navigationTitle("Demo Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
            }
        }
        .onAppear {
            seedDemoOutputIfNeeded()
        }
        .onDisappear {
            terminalController.reset()
        }
    }

    private func seedDemoOutputIfNeeded() {
        guard !didSeed else { return }
        didSeed = true

        let demoLines = [
            "Termex Demo Mode",
            "-----------------",
            "This terminal is simulated and does not connect to live hosts.",
            "Try: help, status, version",
            "",
            prompt
        ]

        feed(demoLines.joined(separator: "\r\n"))
    }

    private func handleTerminalInput(_ data: ArraySlice<UInt8>) {
        let transformed = TerminalInputRouter.applyTypedInput(data, state: &modifierState)
        handleInput(transformed)
    }

    private func handleInput(_ data: ArraySlice<UInt8>) {
        for byte in data {
            switch byte {
            case 13:
                ignoreNextLineFeed = true
                submitCommand()
            case 10:
                if ignoreNextLineFeed {
                    ignoreNextLineFeed = false
                    continue
                }
                submitCommand()
            case 8, 127:
                guard !currentCommand.isEmpty else { continue }
                currentCommand.removeLast()
                terminalController.feed(bytes: [0x08, 0x20, 0x08][0...])
            case 32...126:
                currentCommand.append(Character(UnicodeScalar(byte)))
                terminalController.feed(bytes: [byte][0...])
            default:
                continue
            }
        }
    }

    private func handleExtraKey(_ key: ExtraKey, lock: Bool) {
        guard let bytes = TerminalInputRouter.applyExtraKey(key, lock: lock, state: &modifierState),
              !bytes.isEmpty else { return }
        terminalController.feed(bytes: bytes)
    }

    private func focusTerminalKeyboard() {
        if terminalController.isFirstResponder {
            terminalController.resignFirstResponder()
        } else {
            terminalController.becomeFirstResponder()
        }
    }

    private func feed(_ text: String) {
        let bytes = Array(text.utf8)
        terminalController.feed(bytes: bytes[bytes.startIndex...])
    }

    private func submitCommand() {
        feed("\r\n")

        let trimmed = currentCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        currentCommand = ""

        if let token = trimmed.split(whereSeparator: \.isWhitespace).first,
           supportedCommands.contains(token.lowercased())
        {
            feed("DEMO MODE\r\n")
        }

        feed(prompt)
    }
}

#Preview {
    NavigationStack {
        DemoTerminalView()
    }
}
