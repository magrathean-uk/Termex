import SwiftUI
import TerminalKit

struct DemoTerminalView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var terminalController = TerminalController()
    @State private var ctrlActive = false
    @State private var didSeed = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                TerminalEmulatorView(
                    controller: terminalController,
                    fontName: settings.terminalFontName,
                    fontSize: CGFloat(settings.terminalFontSize),
                    foregroundColor: settings.terminalColorScheme.foregroundColor,
                    backgroundColor: settings.terminalColorScheme.backgroundColor,
                    onInput: handleInput,
                    onResize: { _, _ in }
                )
                .background(Color(settings.terminalColorScheme.backgroundColor))

                VStack {
                    Text("Demo Mode - no live connection")
                        .font(.footnote)
                        .padding(8)
                        .background(Color.black.opacity(0.6))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Spacer()
                }
                .padding()
            }

            ExtraKeysView(ctrlActive: $ctrlActive) { key in
                handleExtraKey(key)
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
    }

    private func seedDemoOutputIfNeeded() {
        guard !didSeed else { return }
        didSeed = true

        let demoLines = [
            "Termex Demo Mode",
            "-----------------",
            "This terminal is read-only and does not connect to live hosts.",
            "",
            "$ whoami",
            "demo_user",
            "$ pwd",
            "/Users/demo",
            "$ ls -la",
            "drwxr-xr-x  5 demo staff   160 Jan 10 10:00 .",
            "drwxr-xr-x  6 demo staff   192 Jan 10 09:30 ..",
            "-rw-r--r--  1 demo staff   418 Jan 10 09:45 README.md",
            "drwxr-xr-x  3 demo staff    96 Jan 10 09:50 termex",
            "$ "
        ]

        feed(demoLines.joined(separator: "\r\n"))
    }

    private func handleInput(_ data: ArraySlice<UInt8>) {
        terminalController.feed(bytes: data)
        if data.contains(10) || data.contains(13) {
            feed("$ ")
        }
    }

    private func handleExtraKey(_ key: ExtraKey) {
        if key == .ctrl {
            ctrlActive.toggle()
            return
        }

        let bytes: [UInt8]
        if ctrlActive, let ctrlByte = key.ctrlModifiedByte {
            bytes = [ctrlByte]
            ctrlActive = false
        } else {
            bytes = key.escapeSequence
        }

        guard !bytes.isEmpty else { return }
        terminalController.feed(bytes: bytes[bytes.startIndex...])
    }

    private func feed(_ text: String) {
        let bytes = Array(text.utf8)
        terminalController.feed(bytes: bytes[bytes.startIndex...])
    }
}

#Preview {
    NavigationStack {
        DemoTerminalView()
    }
}
