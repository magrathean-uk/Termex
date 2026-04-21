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
    @State private var showingActions = false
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
            }, onClose: {
                disconnectAndClose()
            }, onShowSearch: {
                showingSearch = true
            }, onShowActions: {
                showingActions = true
            })
            .navigationTitle(viewModel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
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
            .confirmationDialog("Terminal Actions", isPresented: $showingActions, titleVisibility: .visible) {
                Button("Connection Report") {
                    showingConnectionReport = true
                }

                Button("Port Forwards") {
                    showingForwards = true
                }

                Button("Snippets") {
                    showingSnippets = true
                }

                Button("Share Diagnostics Bundle") {
                    prepareDiagnosticsExport()
                }

                Button("Export Transcript Only") {
                    prepareTranscriptExport()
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
                        disconnectAndClose()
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

    private var terminalChromeBar: some View {
        HStack(spacing: 12) {
            Button(role: .destructive) {
                disconnectAndClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.red)
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: theme.chromeElevatedColor), in: Circle())
            }
            .accessibilityLabel(viewModel.isConnected ? "Disconnect" : "Close")
            .accessibilityIdentifier("terminal.disconnect")

            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                    .lineLimit(1)
                if viewModel.isDemoSession {
                    Text("Simulated session")
                        .font(.caption2)
                        .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                showingForwards = true
            } label: {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: theme.chromeElevatedColor), in: Circle())
            }
            .accessibilityLabel("Port Forwards")
            .accessibilityIdentifier("terminal.portForwards")

            Button {
                showingSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: theme.chromeElevatedColor), in: Circle())
            }
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityIdentifier("terminal.search")

            Button {
                showingActions = true
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: theme.chromeElevatedColor), in: Circle())
            }
            .accessibilityIdentifier("terminal.more")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: theme.chromeBackgroundColor))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(uiColor: theme.chromeBorderColor))
                .frame(height: 1)
        }
    }

    private func disconnectAndClose() {
        SessionStore.shared.remove(serverID: viewModel.server.id)
        dismiss()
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
