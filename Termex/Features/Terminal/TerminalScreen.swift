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
                viewModel.connect(using: modelContext)
            })
            .navigationTitle(viewModel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .onAppear {
                RootRoutePersistence.save(.server(viewModel.server.id))
                viewModel.connect(using: modelContext)
            }
            .terminalAlerts(viewModel, onReconnect: {
                viewModel.connect(using: modelContext)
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
            .background(KnownHostsPromptPresenter(coordinator: .shared))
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
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                prepareDiagnosticsExport()
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .contextMenu {
                Button("Share Diagnostics Bundle") {
                    prepareDiagnosticsExport()
                }
                Button("Export Transcript Only") {
                    prepareTranscriptExport()
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingSnippets = true
            } label: {
                Image(systemName: "text.insert")
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingForwards = true
            } label: {
                Image(systemName: "arrow.triangle.branch")
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingConnectionReport = true
            } label: {
                Image(systemName: "info.circle")
            }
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
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        do {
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
