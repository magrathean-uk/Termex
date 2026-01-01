//
//  TerminalView.swift
//  Termex
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit
@preconcurrency import SwiftTerm

private typealias Color = SwiftUI.Color

struct TerminalScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var server: ServerRecord

    @State private var commandInput: String = ""
    @State private var isExecuting: Bool = false
    @FocusState private var isInputFocused: Bool

    @State private var sessionID = UUID()
    @State private var shellError: String?
    @State private var connectionState: ConnectionState = .connecting

    // Terminal look
    @State private var theme: ThemeRecord?
    @State private var backgroundColor: Color = .black

    // Command history
    @State private var commandHistory: [String] = []
    @State private var historyIndex: Int = -1
    @AppStorage("terminal.commandHistory") private var savedCommandHistory: Data = Data()

    // Modifier states
    @State private var ctrlPressed: Bool = false
    @State private var altPressed: Bool = false
    @State private var cmdPressed: Bool = false
    @AppStorage(SettingsDefaults.keepDisplayOnKey) private var keepDisplayOn = false

    var body: some View {
        VStack(spacing: 0) {
            if shouldShowConnectionBanner {
                connectionStatusHeader
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            SwiftTermContainer(
                sessionID: sessionID,
                hostConfig: server.hostConfig,
                theme: theme,
                colorScheme: colorScheme,
                fontName: server.fontName,
                fontSize: server.fontSize,
                shellError: $shellError,
                connectionState: $connectionState,
                onDetectDistro: handleDistroDetection,
                onExit: {
                    restartSession(shouldResetConnectionState: false)
                }
            )
            .id(sessionID)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(backgroundColor)
            .onTapGesture {
                isInputFocused = false
            }
        }
        .background(backgroundColor.ignoresSafeArea())
        .navigationTitle(server.name.isEmpty ? server.hostname : server.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    restartSession(shouldResetConnectionState: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Reconnect")
            }
        }
        .safeAreaInset(edge: .bottom) {
            inputBar
        }
        .onAppear {
            loadCommandHistory()
            applyIdleTimerSetting()
        }
        .task(id: server.themeID) {
            loadTheme()
        }
        .onChange(of: keepDisplayOn) { _, _ in
            applyIdleTimerSetting()
        }
        .onChange(of: connectionState) { _, newValue in
            if newValue == .connected {
                finalizeDefaultNameIfNeeded()
            }
        }
        .alert(
            "Connection Error",
            isPresented: Binding(
                get: { shellError != nil },
                set: { newValue in
                    if !newValue {
                        shellError = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shellError ?? "Unknown error")
        }
        .onDisappear {
            resetIdleTimer()
            let closingID = sessionID
            Task {
                await SessionManager.shared.stop(sessionID: closingID)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isInputFocused)
        .animation(.default, value: connectionState)
    }

    private func loadTheme() {
        // We now only use the Default theme with the palette fix
        theme = ThemeCatalog.presets.first
        backgroundColor = ColorTokens.terminalBackground
    }

    private var connectionStatusHeader: some View {
        HStack(spacing: DesignTokens.spacing[1]) {
            statusIndicator

            Text(connectionStatusText)
                .font(.captionSemibold)
                .foregroundStyle(ColorTokens.textPrimary)

            Spacer()

            if canReconnect {
                Button("Connect") {
                    restartSession(shouldResetConnectionState: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(ColorTokens.accent)
            }
        }
        .padding(.horizontal, DesignTokens.spacing[3])
        .padding(.vertical, DesignTokens.spacing[1])
        .background(connectionBannerColor)
    }

    private var shouldShowConnectionBanner: Bool {
        switch connectionState {
        case .connected:
            return false
        case .connecting, .disconnected, .error:
            return true
        }
    }

    private var connectionStatusText: String {
        switch connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting..."
        case .disconnected: return "Disconnected"
        case .error: return "Error"
        }
    }

    private var connectionBannerColor: Color {
        switch connectionState {
        case .connected: return Color.green.opacity(0.2)
        case .connecting: return ColorTokens.surface2
        case .disconnected: return ColorTokens.surface2
        case .error: return Color.red.opacity(0.2)
        }
    }

    private var statusIndicator: some View {
        switch connectionState {
        case .connecting:
            return AnyView(
                ProgressView()
                    .controlSize(.small)
                    .tint(ColorTokens.accent)
            )
        case .connected:
            return AnyView(
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
            )
        case .disconnected:
            return AnyView(
                Image(systemName: "wifi.slash")
                    .foregroundStyle(ColorTokens.textSecondary)
            )
        case .error:
            return AnyView(
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.red)
            )
        }
    }

    private var canReconnect: Bool {
        if case .error = connectionState {
            return true
        }
        return connectionState == .disconnected
    }

    private var inputBar: some View {
        VStack(spacing: 0) {
            accessoryBar
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.vertical, DesignTokens.spacing[1])

            Rectangle()
                .frame(height: 1)
                .foregroundStyle(ColorTokens.separator)

            inputField
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.vertical, DesignTokens.spacing[2])
        }
        .background(ColorTokens.surface2)
    }

    private var accessoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.spacing[2]) {
                // Arrows first
                Button(action: { sendSpecialKey("\u{1B}[D") }) {
                    Image(systemName: "arrow.left")
                }
                Button(action: { sendSpecialKey("\u{1B}[C") }) {
                    Image(systemName: "arrow.right")
                }
                Button(action: { navigateHistory(direction: 1) }) {
                    Image(systemName: "arrow.up")
                }
                .disabled(commandHistory.isEmpty)
                Button(action: { navigateHistory(direction: -1) }) {
                    Image(systemName: "arrow.down")
                }
                .disabled(commandHistory.isEmpty)

                Divider().frame(height: 20)

                // Then esc, tab, ctrl, alt, command
                Button("Esc") { sendSpecialKey("\u{1B}") }
                Button("Tab") { sendSpecialKey("\t") }
                Button(ctrlPressed ? "CTRL" : "Ctrl") { ctrlPressed.toggle() }
                    .foregroundStyle(ctrlPressed ? .red : ColorTokens.textPrimary)
                Button(altPressed ? "ALT" : "Alt") { altPressed.toggle() }
                    .foregroundStyle(altPressed ? .red : ColorTokens.textPrimary)
                Button(cmdPressed ? "CMD" : "Cmd") { cmdPressed.toggle() }
                    .foregroundStyle(cmdPressed ? .red : ColorTokens.textPrimary)
            }
        }
    }

    private var inputField: some View {
        HStack(spacing: DesignTokens.spacing[2]) {
            Image(systemName: "chevron.right")
                .foregroundStyle(connectionState == .connected ? ColorTokens.accent : ColorTokens.textSecondary)
                .font(.system(.body, design: .monospaced).weight(.bold))

            TextField("Enter command...", text: $commandInput)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(ColorTokens.textPrimary)
                .tint(ColorTokens.accent)
                .focused($isInputFocused)
                .submitLabel(.send)
                .onSubmit { executeCommand() }
                .disabled(connectionState != .connected)
                .lineLimit(1)

            if !commandInput.isEmpty {
                Button(action: executeCommand) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ColorTokens.accent)
                }
            }
        }
    }

    private func sendSpecialKey(_ key: String) {
        var modifiedKey = key
        if ctrlPressed { modifiedKey = "\u{1}" + modifiedKey }
        if altPressed { modifiedKey = "\u{1B}" + modifiedKey }
        NotificationCenter.default.post(name: .sendTerminalCommand, object: modifiedKey)
        HapticManager.lightTap()
    }

    private func navigateHistory(direction: Int) {
        guard !commandHistory.isEmpty else { return }

        let newIndex = historyIndex + direction
        if newIndex >= 0 && newIndex < commandHistory.count {
            historyIndex = newIndex
            commandInput = commandHistory[commandHistory.count - 1 - historyIndex]
        } else if newIndex < 0 {
            historyIndex = -1
            commandInput = ""
        }
    }

    private func loadCommandHistory() {
        if let decoded = try? JSONDecoder().decode([String].self, from: savedCommandHistory) {
            commandHistory = decoded
        }
    }

    private func saveCommandHistory() {
        let trimmed = Array(commandHistory.suffix(100))
        if let encoded = try? JSONEncoder().encode(trimmed) {
            savedCommandHistory = encoded
        }
    }

    private func executeCommand() {
        guard !commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard connectionState == .connected else { return }

        let command = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        commandInput = ""
        isExecuting = true
        historyIndex = -1

        if commandHistory.last != command {
            commandHistory.append(command)
            saveCommandHistory()
        }

        Task {
            NotificationCenter.default.post(name: .sendTerminalCommand, object: command + "\n")
            await MainActor.run {
                isExecuting = false
            }
        }
    }

    private func handleDistroDetection(_ detected: DistroFamily) {
        guard server.distro != detected else { return }
        server.distro = detected
        try? modelContext.save()
    }

    private func finalizeDefaultNameIfNeeded() {
        guard server.name.isEmpty else { return }
        server.name = server.hostname
        try? modelContext.save()
    }

    private func applyIdleTimerSetting() {
#if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = keepDisplayOn
#endif
    }

    private func resetIdleTimer() {
#if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
#endif
    }

    private func restartSession(shouldResetConnectionState: Bool) {
        let previousID = sessionID
        Task {
            await SessionManager.shared.stop(sessionID: previousID)
            await MainActor.run {
                sessionID = UUID()
                shellError = nil
                if shouldResetConnectionState {
                    connectionState = .connecting
                }
            }
        }
    }
}

struct SwiftTermContainer: UIViewRepresentable {
    let sessionID: UUID
    let hostConfig: HostConfig
    let theme: ThemeRecord?
    let colorScheme: ColorScheme
    let fontName: String?
    let fontSize: Double

    @Binding var shellError: String?
    @Binding var connectionState: ConnectionState
    var onDetectDistro: ((DistroFamily) -> Void)?
    var onExit: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(sessionID: sessionID, hostConfig: hostConfig, parent: self)
    }

    func makeUIView(context: Context) -> SwiftTerm.TerminalView {
        let tv = SwiftTerm.TerminalView(frame: .zero)
        tv.terminalDelegate = context.coordinator
        tv.inputAccessoryView = nil
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartDashesType = .no
        tv.smartQuotesType = .no
        if #available(iOS 11.0, *) {
            tv.contentInsetAdjustmentBehavior = .never
        }
        
        tv.contentInset = .zero
        tv.scrollIndicatorInsets = .zero

        applyAppearance(to: tv)

        context.coordinator.terminalView = tv
        context.coordinator.startSession()
        return tv
    }

    func updateUIView(_ uiView: SwiftTerm.TerminalView, context: Context) {
        context.coordinator.sessionID = sessionID
        context.coordinator.hostConfig = hostConfig
        context.coordinator.parent = self
        if #available(iOS 11.0, *) {
            uiView.contentInsetAdjustmentBehavior = .never
        }
        uiView.contentInset = .zero
        uiView.scrollIndicatorInsets = .zero
        applyAppearance(to: uiView)
    }

    private func applyAppearance(to terminalView: SwiftTerm.TerminalView) {
        let isDark = colorScheme == .dark

        // Explicitly set colors based on the SwiftUI ColorScheme to ensure accuracy
        // Dark Mode: Black BG, White FG
        // Light Mode: White BG, Black FG
        let bgHex = isDark ? "000000" : "FFFFFF"
        let fgHex = isDark ? "FFFFFF" : "000000"
        
        let background = UIColor(hex: bgHex)
        let foreground = UIColor(hex: fgHex)
        
        terminalView.backgroundColor = background
        terminalView.nativeBackgroundColor = background
        terminalView.nativeForegroundColor = foreground
        terminalView.caretColor = foreground

        // Construct dynamic palette
        // ANSI Black (Index 0) -> Matches FG color to ensure visibility
        let visibleBlack = fgHex
        
        // ANSI Bright Black (Index 8) -> Gray
        let visibleBrightBlack = isDark ? "AAAAAA" : "555555"
        
        // ANSI White (Index 7) -> Matches FG color
        let visibleWhite = fgHex
        
        let paletteHex: [String] = [
            visibleBlack,   // 0: Black
            "FF6E67",       // 1: Red
            "5FFA68",       // 2: Green
            "FFFB67",       // 3: Yellow
            "6871FF",       // 4: Blue
            "FF76FF",       // 5: Magenta
            "5FFDFF",       // 6: Cyan
            visibleWhite,   // 7: White
            
            visibleBrightBlack, // 8: Bright Black
            "FF6E67",           // 9: Bright Red
            "5FFA68",           // 10: Bright Green
            "FFFB67",           // 11: Bright Yellow
            "6871FF",           // 12: Bright Blue
            "FF76FF",           // 13: Bright Magenta
            "5FFDFF",           // 14: Bright Cyan
            visibleWhite        // 15: Bright White
        ]

        let palette = paletteHex.map { swiftTermColor(from: $0) }
        terminalView.installColors(palette)

#if os(macOS)
        terminalView.configureNativeColors()
#endif

        let size = CGFloat(max(8, fontSize))
        if let customFont = fontName {
            terminalView.font = UIFont(name: customFont, size: size) ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        } else if let menlo = UIFont(name: "Menlo", size: size) {
            terminalView.font = menlo
        } else {
            terminalView.font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    private func swiftTermColor(from hex: String) -> SwiftTerm.Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)

        let r, g, b: UInt64
        switch cleaned.count {
        case 3:
            r = (int >> 8) * 17
            g = (int >> 4 & 0xF) * 17
            b = (int & 0xF) * 17
        case 6, 8:
            r = (int >> 16) & 0xFF
            g = (int >> 8) & 0xFF
            b = int & 0xFF
        default:
            r = 0
            g = 0
            b = 0
        }

        // Scale 8-bit (0-255) to 16-bit (0-65535)
        return SwiftTerm.Color(red: UInt16(r * 257), green: UInt16(g * 257), blue: UInt16(b * 257))
    }

    final class Coordinator: NSObject, SwiftTerm.TerminalViewDelegate {
        var sessionID: UUID
        var hostConfig: HostConfig
        var terminalView: SwiftTerm.TerminalView?
        var session: TerminalShellSession?
        var outputTask: Task<Void, Never>?
        var parent: SwiftTermContainer
        private var pendingResize: (cols: Int, rows: Int)?
        private var didDetectDistro = false

        init(sessionID: UUID, hostConfig: HostConfig, parent: SwiftTermContainer) {
            self.sessionID = sessionID
            self.hostConfig = hostConfig
            self.parent = parent
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(handleCommand(_:)), name: .sendTerminalCommand, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(handleCopy(_:)), name: .copyTerminalSelection, object: nil)
        }

        @objc func handleCommand(_ notification: Notification) {
            guard let command = notification.object as? String else { return }
            Task {
                try? await session?.send(command)
            }
        }

        @objc func handleCopy(_ notification: Notification) {
            terminalView?.copy(nil)
        }

        func startSession() {
            outputTask?.cancel()
            outputTask = nil
            Task {
                do {
                    await MainActor.run {
                        self.parent.connectionState = .connecting
                    }
                    let s = try await SessionManager.shared.startShell(sessionID: sessionID, hostConfig: hostConfig)
                    session = s
                    // Use TERM=xterm to prevent remote shell from using 256-color indices (like 16) that might bypass our palette
                    try? await s.send("export TERM=xterm; stty -ixon; printf '\\033[0m\\033[?25h'; clear\n")
                    await MainActor.run { [weak self] in
                        self?.applyPendingResize()
                    }
                    await detectDistroIfNeeded()
                    outputTask = Task {
                        for await bytes in s.output {
                            await MainActor.run { [weak self] in
                                self?.terminalView?.feed(byteArray: bytes[bytes.startIndex...])
                            }
                        }
                        await MainActor.run { [weak self] in
                            self?.parent.connectionState = .disconnected
                            self?.parent.onExit?()
                        }
                    }
                    await MainActor.run {
                        self.parent.connectionState = .connected
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.parent.shellError = error.localizedDescription
                        self?.parent.connectionState = .error(message: error.localizedDescription)
                    }
                }
            }
        }

        private func detectDistroIfNeeded() async {
            guard !didDetectDistro, hostConfig.distro == nil else { return }
            didDetectDistro = true
            do {
                let output = try await SSHClient.shared.execute(on: hostConfig, command: .detectDistro, timeout: 5)
                if let detected = DistroFamily.detect(from: output) {
                    await MainActor.run { [weak self] in
                        self?.parent.onDetectDistro?(detected)
                    }
                }
            } catch {}
        }

        func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
            Task {
                let str = String(decoding: data, as: UTF8.self)
                try? await session?.send(str)
            }
        }

        func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
        private func applyPendingResize() {
            if let pendingResize {
                session?.resize(columns: pendingResize.cols, rows: pendingResize.rows)
            } else if let terminalView {
                let terminal = terminalView.getTerminal()
                session?.resize(columns: terminal.cols, rows: terminal.rows)
            }
        }

        func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
            pendingResize = (newCols, newRows)
            session?.resize(columns: newCols, rows: newRows)
        }
        func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
        func bell(source: SwiftTerm.TerminalView) {}
        func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}

        func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
            let str = String(data: content, encoding: .utf8)
            UIPasteboard.general.string = str
        }

        func requestPaste(source: SwiftTerm.TerminalView) -> String? {
            UIPasteboard.general.string
        }

        func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String : String]) {}

        deinit {
            outputTask?.cancel()
            NotificationCenter.default.removeObserver(self)
            let closingID = sessionID
            Task {
                await SessionManager.shared.stop(sessionID: closingID)
            }
        }
    }
}

extension Notification.Name {
    static let sendTerminalCommand = Notification.Name("sendTerminalCommand")
    static let copyTerminalSelection = Notification.Name("copyTerminalSelection")
}
