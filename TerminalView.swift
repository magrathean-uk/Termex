//
//  TerminalView.swift
//  Nodex
//

import SwiftUI
import UniformTypeIdentifiers
import SwiftTerm
import UIKit

private typealias Color = SwiftUI.Color

struct TerminalScreen: View {
    let server: HostConfig
    @State private var commandInput: String = ""
    @State private var isExecuting: Bool = false
    @State private var showingShortcuts: Bool = false
    @FocusState private var isInputFocused: Bool
    @State private var sessionID = UUID()
    @State private var shellError: String?
    @State private var connectionState: ConnectionState = .connecting
    
    // Command history
    @State private var commandHistory: [String] = []
    @State private var historyIndex: Int = -1
    @AppStorage("terminal.commandHistory") private var savedCommandHistory: Data = Data()
    
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            
            VStack(spacing: 0) {
                // Connection Status Header
                if connectionState != .connected {
                    connectionStatusHeader
                        .transition(.move(edge: .top))
                }
                
                SwiftTermContainer(
                    hostConfig: server,
                    shellError: $shellError,
                    connectionState: $connectionState,
                    onExit: {
                        sessionID = UUID()
                    }
                )
                .id(sessionID)
                .background(Color.black)
                .onTapGesture {
                    isInputFocused = false
                }
                
                // Input Area
                VStack(spacing: 0) {
                    Divider().background(Color.white.opacity(0.15))
                    
                    if isInputFocused {
                        accessoryBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    
                    inputField
                }
                .background(Color(hex: "1C1C1E")) // System Gray 6 equivalent dark
            }
        }
        .navigationTitle(server.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task {
                        sessionID = UUID()
                        shellError = nil
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                 Button {
                    showingShortcuts = true
                } label: {
                    Image(systemName: "command")
                }
            }
        }
        .sheet(isPresented: $showingShortcuts) {
            CommandShortcutsSheet { shortcut in
                commandInput = shortcut.command
                executeCommand()
                showingShortcuts = false
            }
        }
        .onAppear(perform: loadCommandHistory)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isInputFocused)
        .animation(.default, value: connectionState)
    }
    
    // MARK: - Connection Header
    
    private var connectionStatusHeader: some View {
        HStack(spacing: 8) {
            if connectionState == .connecting {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            } else {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.white)
            }
            
            Text(connectionStatusText)
                .font(.caption.bold())
                .foregroundStyle(.white)
            
            if case .error(let message) = connectionState {
                Text("• \(message)")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            
            Spacer()
            
            if connectionState == .disconnected || connectionState == .error(message: "") {
                Button("Connect") {
                    sessionID = UUID()
                    shellError = nil
                    connectionState = .connecting
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(.white)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(connectionBannerColor)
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
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .gray
        case .error: return .red
        }
    }
    
    // MARK: - Input Components
    
    private var accessoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                Button("Esc") { sendSpecialKey("\u{1B}") }
                Button("Ctrl-C") { sendSpecialKey("\u{03}") }
                Button("Tab") { sendSpecialKey("\t") }
                
                Divider().frame(height: 20)
                
                Button(action: { navigateHistory(direction: 1) }) {
                    Image(systemName: "arrow.up")
                }
                .disabled(commandHistory.isEmpty)
                
                Button(action: { navigateHistory(direction: -1) }) {
                    Image(systemName: "arrow.down")
                }
                .disabled(commandHistory.isEmpty)
                
                Divider().frame(height: 20)
                
                Button("Paste") {
                    if let string = UIPasteboard.general.string {
                        commandInput += string
                    }
                }

                Button("Copy") {
                    NotificationCenter.default.post(name: .copyTerminalSelection, object: nil)
                }
                
                Button("Clear") {
                    commandInput = ""
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color.white.opacity(0.05))
    }
    
    private var inputField: some View {
        HStack(spacing: 12) {
            Image(systemName: "chevron.right")
                .foregroundStyle(connectionState == .connected ? .green : .secondary)
                .font(.system(.body, design: .monospaced).weight(.bold))
            
            TextField("Enter command...", text: $commandInput)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .focused($isInputFocused)
                .submitLabel(.send)
                .onSubmit { executeCommand() }
                .disabled(connectionState != .connected)
                .onChange(of: commandInput) { _, _ in
                    if historyIndex != -1 && !commandHistory.isEmpty {
                        let historyCommand = historyIndex < commandHistory.count ? commandHistory[commandHistory.count - 1 - historyIndex] : ""
                        if commandInput != historyCommand {
                            historyIndex = -1
                        }
                    }
                }
            
            if !commandInput.isEmpty {
                Button(action: executeCommand) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(16)
    }
    
    // MARK: - Logic
    
    private func sendSpecialKey(_ key: String) {
        NotificationCenter.default.post(name: .sendTerminalCommand, object: key)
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
}

// MARK: - SwiftTerm Container

struct SwiftTermContainer: UIViewRepresentable {
    let hostConfig: HostConfig
    @Binding var shellError: String?
    @Binding var connectionState: ConnectionState
    var onExit: (() -> Void)?
    
    func makeCoordinator() -> Coordinator {
        Coordinator(hostConfig: hostConfig, parent: self)
    }
    
    func makeUIView(context: Context) -> SwiftTerm.TerminalView {
        let tv = SwiftTerm.TerminalView(frame: .zero)
        tv.backgroundColor = .black
        tv.nativeBackgroundColor = .black
        tv.terminalDelegate = context.coordinator
        tv.inputAccessoryView = nil // We use our own input area
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartDashesType = .no
        tv.smartQuotesType = .no
        
        // Font
        if let font = UIFont(name: "Menlo", size: 12) {
            tv.font = font
        }
        
        context.coordinator.terminalView = tv
        context.coordinator.startSession()
        return tv
    }
    
    func updateUIView(_ uiView: SwiftTerm.TerminalView, context: Context) {
        context.coordinator.hostConfig = hostConfig
        context.coordinator.parent = self
    }
    
    final class Coordinator: NSObject, SwiftTerm.TerminalViewDelegate {
        var hostConfig: HostConfig
        var terminalView: SwiftTerm.TerminalView?
        var session: TerminalShellSession?
        var outputTask: Task<Void, Never>?
        var forwardingSession: PortForwardingSession?
        var parent: SwiftTermContainer
        
        init(hostConfig: HostConfig, parent: SwiftTermContainer) {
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
                    if let forwardingSession = forwardingSession {
                        await forwardingSession.stopAll()
                        self.forwardingSession = nil
                    }
                    await MainActor.run {
                        self.parent.connectionState = .connecting
                    }
                    let s = try await SSHClient.shared.startShell(on: hostConfig)
                    session = s
                    if !hostConfig.portForwardRules.isEmpty || hostConfig.agentForwardingEnabled {
                        forwardingSession = try await SSHClient.shared.startForwarding(on: hostConfig)
                    }
                    try? await s.send("export TERM=xterm-256color; stty -ixon; clear\n")
                    outputTask = Task {
                        for await chunk in s.output {
                            let bytes = Array(chunk.utf8)
                            await MainActor.run { [weak self] in
                                self?.terminalView?.feed(byteArray: bytes[...])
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
        
        func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
            Task {
                let str = String(decoding: data, as: UTF8.self)
                try? await session?.send(str)
            }
        }
        
        func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
        func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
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
            let session = session
            Task { [session] in await session?.close() }
        }
    }
}

extension Notification.Name {
    static let sendTerminalCommand = Notification.Name("sendTerminalCommand")
    static let copyTerminalSelection = Notification.Name("copyTerminalSelection")
}

// MARK: - Command Shortcuts

struct CommandShortcut: Identifiable {
    let id = UUID()
    let name: String
    let command: String
    let icon: String
    let category: String
}

private let commandShortcuts: [CommandShortcut] = [
    CommandShortcut(name: "System Info", command: "uname -a", icon: "info.circle", category: "System"),
    CommandShortcut(name: "Uptime", command: "uptime", icon: "clock", category: "System"),
    CommandShortcut(name: "Disk Usage", command: "df -h", icon: "internaldrive", category: "Resources"),
    CommandShortcut(name: "Memory", command: "free -h", icon: "memorychip", category: "Resources"),
    CommandShortcut(name: "Top Processes", command: "ps aux --sort=-%mem | head -15", icon: "list.bullet", category: "Resources"),
    CommandShortcut(name: "Docker PS", command: "docker ps -a", icon: "shippingbox", category: "Docker"),
    CommandShortcut(name: "IP Addresses", command: "ip addr show", icon: "network", category: "Network"),
]

struct CommandShortcutsSheet: View {
    let onSelect: (CommandShortcut) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    
    var filteredShortcuts: [CommandShortcut] {
        if searchText.isEmpty { return commandShortcuts }
        return commandShortcuts.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }
    
    var body: some View {
        NavigationStack {
            List {
                ForEach(filteredShortcuts) { shortcut in
                    Button {
                        onSelect(shortcut)
                    } label: {
                        HStack {
                            Image(systemName: shortcut.icon)
                                .frame(width: 24)
                            VStack(alignment: .leading) {
                                Text(shortcut.name).font(.headline)
                                Text(shortcut.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .searchable(text: $searchText)
            .navigationTitle("Shortcuts")
            .toolbar {
                Button("Cancel") { dismiss() }
            }
        }
    }
}
