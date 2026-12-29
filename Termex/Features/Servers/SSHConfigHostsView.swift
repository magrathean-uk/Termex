import SwiftUI
import ConfigKit
import SwiftData
import UniformTypeIdentifiers

@MainActor @Observable
final class SSHConfigHostsViewModel {
    var hosts: [ResolvedHostConfig] = []
    /// What the config asks for and Termex does not do.
    var notices: [String] = []
    /// What the user has to know after an import or after the config was cleared.
    var changeMessage: String?
    var errorMessage: String?
    var locationDescription: String?
    var isLoading = false
    /// True once a refresh has finished (with hosts, none or a failure). Until then the list is
    /// loading, never "empty".
    var hasLoaded = false
    var loadFailure: String?
    var hasConfig = false
    /// Bumped by every refresh and by clear(); a late completion from an older one is dropped.
    private var generation = 0
    /// The import that the rows come from. Another screen can import a config too.
    private var loadedImportDate: Date?
    @ObservationIgnored private let importJob = SSHConfigImportJob()

    /// Coming back from a host must not reload the list, or it loses its place.
    func refreshIfNeeded() {
        guard !isLoading, !hasLoaded || loadedImportDate != ConfigStore.lastImportDate() else { return }
        refresh()
    }

    /// The rows stay on screen until the new ones are there.
    func refresh() {
        errorMessage = nil
        loadFailure = nil
        isLoading = true
        generation += 1
        let current = generation
        // Read before the file, so that an import in the meantime still counts as a change.
        let importDate = ConfigStore.lastImportDate()
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let overview = try ConfigStore.overview()
                    let location = ConfigStore.locationDescription()
                    return (overview, location)
                }.value

                guard current == generation else { return }
                hosts = result.0.hosts
                notices = result.0.notices
                locationDescription = result.1
                hasConfig = true
            } catch ConfigStoreError.missingBookmark {
                guard current == generation else { return }
                hosts = []
                notices = []
                locationDescription = nil
                hasConfig = false
                // No config selected yet — expected initial state, not an error
            } catch {
                guard current == generation else { return }
                hosts = []
                notices = []
                hasConfig = true
                loadFailure = UserFacingMessage.config(error)
                locationDescription = ConfigStore.locationDescription()
            }
            loadedImportDate = importDate
            isLoading = false
            hasLoaded = true
        }
    }

    func importConfig(from url: URL, in context: ModelContext) {
        importJob.start(from: url, in: context) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let imported):
                generation += 1
                hosts = imported.overview.hosts
                notices = imported.overview.notices
                locationDescription = imported.location
                loadedImportDate = imported.importDate
                changeMessage = imported.message
                errorMessage = nil
                loadFailure = nil
                hasConfig = true
                isLoading = false
                hasLoaded = true
            case .failure(let error):
                errorMessage = UserFacingMessage.config(error)
            }
        }
    }

    func cancelImport() {
        importJob.cancel()
    }

    func clear(in context: ModelContext, storage: ConfigStorage = .standard) {
        cancelImport()
        do {
            changeMessage = try ConfigStore.clearConfig(in: context, storage: storage)
        } catch {
            errorMessage = UserFacingMessage.config(error)
            return
        }
        generation += 1
        loadedImportDate = nil
        hosts = []
        notices = []
        locationDescription = nil
        hasConfig = false
        loadFailure = nil
        isLoading = false
        hasLoaded = true
    }

    var listState: ImportListState {
        if !hasLoaded || (isLoading && hosts.isEmpty) { return .loading }
        if let loadFailure {
            return .unavailable(title: "Config Unavailable", message: loadFailure, recovery: .retry)
        }
        if !hasConfig {
            return .unavailable(
                title: "No ssh_config Selected",
                message: "Choose an ssh_config file or folder to list its hosts.",
                recovery: .chooseFile
            )
        }
        return hosts.isEmpty ? .empty(message: "No hosts found.") : .loaded
    }
}

struct SSHConfigHostsView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel = SSHConfigHostsViewModel()
    @State private var showingImporter = false
    @State private var exportURL: URL?
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]

    var body: some View {
        List {
            Section("Config") {
                if let location = viewModel.locationDescription {
                    Text(location)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No ssh_config selected")
                        .foregroundStyle(.secondary)
                }

                Button("Import Config") {
                    viewModel.cancelImport()
                    showingImporter = true
                }

                Button("Export Saved Servers") {
                    exportSavedServers()
                }
                .disabled(servers.isEmpty)

                if viewModel.locationDescription != nil {
                    Button("Clear Config", role: .destructive) {
                        viewModel.clear(in: modelContext)
                    }
                }
            }

            if !viewModel.notices.isEmpty {
                Section("Not Used by Termex") {
                    ForEach(viewModel.notices, id: \.self) { notice in
                        Text(notice)
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Hosts") {
                if viewModel.listState == .loaded {
                    // By alias: every reading of the file makes new ids, and the list would jump.
                    ForEach(viewModel.hosts, id: \.hostAlias) { host in
                        NavigationLink {
                            SSHConfigHostDetailView(host: host)
                        } label: {
                            hostRow(host)
                        }
                    }
                } else {
                    ImportListStatusRow(state: viewModel.listState, loadingTitle: "Reading ssh_config") { recovery in
                        switch recovery {
                        case .chooseFile:
                            viewModel.cancelImport()
                            showingImporter = true
                        default: viewModel.refresh()
                        }
                    }
                }
            }
        }
        .navigationTitle("SSH Config")
        .onAppear {
            viewModel.refreshIfNeeded()
        }
        .onDisappear {
            viewModel.cancelImport()
        }
        .refreshable {
            viewModel.refresh()
        }
        .alert(
            "Config Error",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage ?? "Unknown error")
        }
        .alert(
            "SSH Config Changed",
            isPresented: Binding(
                get: { viewModel.changeMessage != nil },
                set: { if !$0 { viewModel.changeMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.changeMessage ?? "")
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.folder, .data, .plainText],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    viewModel.importConfig(from: url, in: modelContext)
                }
            case .failure(let error):
                viewModel.errorMessage = UserFacingMessage.config(error)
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
    }

    private func hostRow(_ host: ResolvedHostConfig) -> some View {
        let port = host.port ?? 22
        let saved = SavedServerMatcher.savedServer(
            host: host.hostName, port: port, user: host.user, in: servers
        )
        return VStack(alignment: .leading, spacing: 4) {
            // Source label (the Host alias) and resolved destination stay distinct.
            Text(host.hostAlias)
                .font(TermexDesign.Typography.rowTitle)
            Text("ssh_config · \(SavedServerMatcher.destination(user: host.user ?? "?", host: host.hostName, port: port))")
                .font(TermexDesign.Typography.body)
                .foregroundStyle(.secondary)
            if let saved {
                SavedBadge(savedName: saved.displayName)
            }
        }
    }

    private func exportSavedServers() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("TermexExports", isDirectory: true)
            let text = SSHConfigImportSupport.exportConfig(servers: servers)
            exportURL = try ExportFolder.write(in: directory) { folder in
                let url = folder.appendingPathComponent("ssh_config")
                try text.write(to: url, atomically: true, encoding: .utf8)
                return url
            }
        } catch {
            viewModel.errorMessage = error.localizedDescription
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            ExportFolder.remove(exportURL)
        }
        exportURL = nil
    }
}

struct SSHConfigHostDetailView: View {
    let host: ResolvedHostConfig

    var body: some View {
        List {
            Section("Connection") {
                row("Host", host.hostName)
                row("User", host.user ?? "-")
                row("Port", String(host.port ?? 22))
                row("ForwardAgent", boolString(host.forwardAgent))
                if let interval = host.serverAliveInterval {
                    row("ServerAliveInterval", interval == 0 ? "Off" : "\(interval) s")
                }
                if !host.allowsPassword {
                    row("Password login", "No")
                }
                if !host.allowsKeys {
                    row("Key login", "No")
                }
            }

            Section("Identities") {
                if host.identityFiles.isEmpty {
                    Text("No identity files.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(host.identityFiles, id: \.self) { value in
                        Text(value)
                    }
                }
                row("IdentitiesOnly", boolString(host.identitiesOnly))
            }

            Section("ProxyJump") {
                if let proxyCommand = host.proxyCommand {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(proxyCommand)
                        Text("Termex cannot follow this route. Choose a jump host for the server instead.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if host.proxyJump.isEmpty {
                    Text("No proxy jump.")
                        .foregroundStyle(.secondary)
                } else {
                    Text(host.proxyJump.joined(separator: ", "))
                }
            }

            let forwards = SSHConfigImportSupport.portForwards(from: host)
            if !forwards.isEmpty {
                Section("Port Forwards") {
                    ForEach(forwards, id: \.summary) { forward in
                        Text(forward.summary)
                    }
                }
            }

            if !host.ignoredDirectives.isEmpty {
                Section {
                    ForEach(host.ignoredDirectives, id: \.self) { directive in
                        Text(directive)
                    }
                } header: {
                    Text("Not Used by Termex")
                } footer: {
                    Text(ignoredDirectivesFooter)
                }
            }
        }
        .navigationTitle(host.hostAlias)
    }

    private var ignoredDirectivesFooter: String {
        let text = "The config sets these for this host, but they have no effect in Termex."
        guard host.ignoredDirectives.contains(where: { $0.caseInsensitiveCompare("HostKeyAlias") == .orderedSame }) else {
            return text
        }
        return text + " Without HostKeyAlias, servers that share an address and a port also share one trusted host key."
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
        }
    }

    private func boolString(_ value: Bool?) -> String {
        guard let value else { return "-" }
        return value ? "Yes" : "No"
    }
}
