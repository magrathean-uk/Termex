import SwiftData
import SwiftUI
import TerminalKit

struct TerminalScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    private var viewModel: TerminalSessionViewModel
    @State private var showingForwards = false
    @State private var showingSnippets = false
    @State private var showingConnectionReport = false
    @State private var showingSearch = false
    @State private var exportURL: URL?
    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    init(server: ServerProfile) {
        if let vm = SessionStore.shared.viewModel(for: server) {
            self.viewModel = vm
        } else {
            let vm = TerminalSessionViewModel(server: server)
            vm.errorMessage = "Session limit reached (\(SessionStore.maxSessions)). Close an existing session first."
            self.viewModel = vm
        }
    }

    var body: some View {
        TerminalSurfaceView(viewModel: viewModel, onReconnect: {
                viewModel.requestReconnect(using: modelContext)
            }, onReconnectWithoutTmux: {
                viewModel.requestReconnectWithoutTmux(using: modelContext)
            })
            .accessibilityIdentifier("terminal.screen")
            .navigationTitle(viewModel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color(uiColor: theme.chromeBackgroundColor), for: .navigationBar)
            .toolbarColorScheme(theme.preferredChromeColorScheme, for: .navigationBar)
            .onAppear {
                Log.sessionDebug("terminal screen onAppear server id=\(viewModel.server.id.uuidString) name=\(viewModel.server.displayName)")
                RootRoutePersistence.save(.server(viewModel.server.id))
                viewModel.connect(using: modelContext)
            }
            .terminalAlerts(viewModel, onReconnect: {
                viewModel.requestReconnect(using: modelContext)
            })
            .sheet(isPresented: $showingForwards) {
                ForwardsView(viewModel: viewModel)
            }
            .sheet(isPresented: $showingSnippets) {
                SnippetsView { command in
                    viewModel.sendSnippet(command)
                }
            }
            .sheet(isPresented: $showingConnectionReport) {
                ConnectionReportView(viewModel: viewModel)
            }
            .sheet(isPresented: $showingSearch) {
                NavigationStack {
                    TerminalSearchView(controller: viewModel.terminalController)
                }
                .preferredColorScheme(theme.preferredChromeColorScheme)
            }
            .sheet(
                isPresented: Binding(
                    get: { exportURL != nil },
                    set: { if !$0 { cleanupExportURL() } }
                )
            ) {
                if let exportURL {
                    ActivityView(activityItems: [exportURL])
                        .ignoresSafeArea()
                }
            }
            .overlay(KnownHostsPromptPresenter(coordinator: .shared))
            .keyboardShortcut(.escape, modifiers: [])
            .onKeyPress(.escape) {
                viewModel.send([0x1B][0...])
                return .handled
            }
            .background {
                Group {
                    Button("") {
                        if !viewModel.isConnected {
                            viewModel.connect(using: modelContext)
                        }
                    }
                    .keyboardShortcut("r", modifiers: .command)

                    Button("") {
                        SessionStore.shared.remove(serverID: viewModel.server.id)
                        dismiss()
                    }
                    .keyboardShortcut("w", modifiers: .command)

                    Button("") {
                        viewModel.terminalController.reset()
                    }
                    .keyboardShortcut("k", modifiers: .command)

                }
                .opacity(0)
            }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(viewModel.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                    .lineLimit(1)
                if viewModel.isDemoSession {
                    Text("Simulated session")
                        .font(.caption2)
                        .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Connection Report", systemImage: "info.circle") {
                    showingConnectionReport = true
                }

                Button("Port Forwards", systemImage: "arrow.triangle.branch") {
                    showingForwards = true
                }

                Button("Snippets", systemImage: "text.insert") {
                    showingSnippets = true
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])

                Divider()

                Button("Share Diagnostics Bundle", systemImage: "square.and.arrow.up") {
                    prepareDiagnosticsExport()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button("Export Transcript Only", systemImage: "doc.plaintext") {
                    prepareTranscriptExport()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
            }
            .accessibilityIdentifier("terminal.more")
        }
        ToolbarItem(placement: .topBarLeading) {
            if viewModel.isConnected {
                Button(role: .destructive) {
                    SessionStore.shared.remove(serverID: viewModel.server.id)
                } label: {
                    Label("Disconnect", systemImage: "xmark.circle")
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func prepareTranscriptExport() {
        let transcript = viewModel.terminalController.exportTranscript()
        guard !transcript.isEmpty else {
            viewModel.errorMessage = "The terminal transcript is empty."
            return
        }

        let safeServerName = viewModel.server.displayName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let fileName = "\(safeServerName)-transcript.txt"
        let baseDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let exportDirectory = baseDirectory.appendingPathComponent("TermexExports", isDirectory: true)
        let destination = exportDirectory.appendingPathComponent(fileName)

        do {
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            try transcript.write(to: destination, options: .atomic)
            exportURL = destination
        } catch {
            viewModel.errorMessage = "Failed to export transcript: \(error.localizedDescription)"
        }
    }

    private func prepareDiagnosticsExport() {
        do {
            exportURL = try DiagnosticsArchiveBuilder.buildArchive(
                for: DiagnosticsArchiveRequest(
                    scopeName: viewModel.server.displayName,
                    serverID: viewModel.server.id,
                    connectionReport: viewModel.connectionReport,
                    transcript: viewModel.terminalController.exportTranscript()
                )
            )
        } catch {
            viewModel.errorMessage = "Failed to create diagnostics bundle: \(error.localizedDescription)"
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}
