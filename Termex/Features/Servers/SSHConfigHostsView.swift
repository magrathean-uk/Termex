import SwiftUI
import ConfigKit
import SwiftData
import UniformTypeIdentifiers

@MainActor @Observable
final class SSHConfigHostsViewModel {
    var hosts: [ResolvedHostConfig] = []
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

    func refresh() {
        errorMessage = nil
        loadFailure = nil
        isLoading = true
        generation += 1
        let current = generation
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let resolved = try ConfigStore.resolveHosts()
                    let location = ConfigStore.locationDescription()
                    return (resolved, location)
                }.value

                guard current == generation else { return }
                hosts = result.0
                locationDescription = result.1
                hasConfig = true
            } catch ConfigStoreError.missingBookmark {
                guard current == generation else { return }
                hosts = []
                hasConfig = false
                // No config selected yet — expected initial state, not an error
            } catch {
                guard current == generation else { return }
                hosts = []
                hasConfig = true
                loadFailure = UserFacingMessage.config(error)
                locationDescription = ConfigStore.locationDescription()
            }
            isLoading = false
            hasLoaded = true
        }
    }

    func saveBookmark(url: URL) {
        do {
            try ConfigStore.saveBookmark(for: url)
            refresh()
        } catch {
            errorMessage = UserFacingMessage.config(error)
        }
    }

    func clear() {
        generation += 1
        ConfigStore.clearBookmark()
        hosts = []
        locationDescription = nil
        hasConfig = false
        loadFailure = nil
        isLoading = false
        hasLoaded = true
    }

    var listState: ImportListState {
        if isLoading || !hasLoaded { return .loading }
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
                    showingImporter = true
                }

                Button("Export Saved Servers") {
                    exportSavedServers()
                }
                .disabled(servers.isEmpty)

                if viewModel.locationDescription != nil {
                    Button("Clear Config", role: .destructive) {
                        viewModel.clear()
                    }
                }
            }

            Section("Hosts") {
                if viewModel.listState == .loaded {
                    ForEach(viewModel.hosts) { host in
                        NavigationLink {
                            SSHConfigHostDetailView(host: host)
                        } label: {
                            hostRow(host)
                        }
                    }
                } else {
                    ImportListStatusRow(state: viewModel.listState, loadingTitle: "Reading ssh_config") { recovery in
                        switch recovery {
                        case .chooseFile: showingImporter = true
                        default: viewModel.refresh()
                        }
                    }
                }
            }
        }
        .navigationTitle("SSH Config")
        .onAppear {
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
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.folder, .data, .plainText],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    viewModel.saveBookmark(url: url)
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
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("ssh_config")
            try SSHConfigImportSupport.exportConfig(servers: servers).write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
        } catch {
            viewModel.errorMessage = error.localizedDescription
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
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
                if host.proxyJump.isEmpty {
                    Text("No proxy jump.")
                        .foregroundStyle(.secondary)
                } else {
                    Text(host.proxyJump.joined(separator: ", "))
                }
            }
        }
        .navigationTitle(host.hostAlias)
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
