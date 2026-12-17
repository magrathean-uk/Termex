import SwiftUI
import TerminalKit

struct DemoTerminalView: View {
    @Environment(\.dismiss) private var dismiss
    private var settings = AppSettings.shared
    @State private var terminalController = TerminalController()
    @State private var modifierState = TerminalInputModifierState()
    @State private var session: LocalTerminalTransportSession?
    @State private var outputTask: Task<Void, Never>?
    @State private var inputTask: Task<Void, Never>?
    @State private var input: AsyncStream<Data>.Continuation?

    private var theme: TerminalColorScheme { settings.terminalColorScheme }

    var body: some View {
        VStack(spacing: 0) {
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
        .terminalNavigationChrome(
            title: "Demo Terminal",
            subtitle: "Simulated demo server, no live connection",
            theme: theme
        )
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(role: .close) {
                    dismiss()
                }
                .accessibilityIdentifier("BackButton")
            }
        }
        .onAppear {
            startSessionIfNeeded()
        }
        .onDisappear {
            outputTask?.cancel()
            outputTask = nil
            input?.finish()
            input = nil
            inputTask?.cancel()
            inputTask = nil
            if let session {
                Task { await session.close() }
            }
            session = nil
            terminalController.reset()
        }
    }

    private func startSessionIfNeeded() {
        guard session == nil else { return }
        let demoSession = DemoServer.makeTerminalSession()
        session = demoSession
        // One FIFO writer keeps keystrokes in order.
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        input = continuation
        inputTask = Task {
            for await payload in stream {
                try? await demoSession.send(payload)
            }
        }
        outputTask = Task { @MainActor in
            for await chunk in demoSession.output {
                guard !Task.isCancelled else { break }
                terminalController.feed(bytes: chunk[chunk.startIndex...])
            }
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private func handleTerminalInput(_ data: ArraySlice<UInt8>) {
        let transformed = TerminalInputRouter.applyTypedInput(data, state: &modifierState)
        send(transformed)
    }

    private func send(_ data: ArraySlice<UInt8>) {
        guard !data.isEmpty else { return }
        input?.yield(Data(data))
    }

    private func handleExtraKey(_ key: ExtraKey, lock: Bool) {
        guard let bytes = TerminalInputRouter.applyExtraKey(key, lock: lock, state: &modifierState),
              !bytes.isEmpty else { return }
        send(bytes)
    }

    private func focusTerminalKeyboard() {
        if terminalController.isFirstResponder {
            terminalController.resignFirstResponder()
        } else {
            terminalController.becomeFirstResponder()
        }
    }
}

#Preview {
    NavigationStack {
        DemoTerminalView()
    }
}
