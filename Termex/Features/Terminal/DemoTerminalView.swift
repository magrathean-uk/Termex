import Foundation
import SwiftUI
import TerminalKit

struct DemoTerminalView: View {
    @Environment(\.dismiss) private var dismiss
    private var settings = AppSettings.shared
    @State private var terminalController = TerminalController()
    @State private var userInput: TerminalInputSession?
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
                palette: settings.terminalColorScheme.terminalPalette,
                rendererBackend: settings.terminalRenderingBackend,
                onPaste: { userInput?.handlePaste($0) ?? false },
                onInput: { userInput?.handleInput($0) },
                onResize: { _, _ in }
            )
            .background(Color(settings.terminalColorScheme.backgroundColor))
            .contentShape(Rectangle())
            .accessibilityIdentifier("demoTerminal.screen")
            .accessibilityValue(terminalController.isKeyboardFocused ? "focused" : "unfocused")

            ExtraKeysView(
                ctrlMode: userInput?.state.ctrlMode ?? .inactive,
                altMode: userInput?.state.altMode ?? .inactive,
                onHideKeyboard: { terminalController.resignFirstResponder() }
            ) { key, lock in
                userInput?.handleKey(key, lock: lock)
            }
        }
        .terminalInputQuestions(userInput)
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
            userInput = nil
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
        // The demo shell answers every key at once, so it does not follow Force Line Mode.
        userInput = TerminalInputSession(
            controller: terminalController,
            settings: { TerminalRuntimeSettings() },
            isConnected: { true },
            send: { continuation.yield(Data($0)) }
        )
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
}
