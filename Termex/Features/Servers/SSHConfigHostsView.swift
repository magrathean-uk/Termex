import SwiftUI
import ConfigKit
import SwiftData
import UniformTypeIdentifiers

@MainActor @Observable
final class SSHConfigHostsViewModel {
    var hosts: [ResolvedHostConfig] = []
    var errorMessage: String?
    var locationDescription: String?

    func refresh() {
        errorMessage = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let resolved = try ConfigStore.resolveHosts()
                    let location = ConfigStore.locationDescription()
                    return (resolved, location)
                }.value

                hosts = result.0
                locationDescription = result.1
            } catch ConfigStoreError.missingBookmark {
                hosts = []
                // No config selected yet — expected initial state, not an error
            } catch {
                hosts = []
                errorMessage = UserFacingMessage.config(error)
                locationDescription = ConfigStore.locationDescription()
            }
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
        ConfigStore.clearBookmark()
        hosts = []
        locationDescription = nil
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
                if viewModel.hosts.isEmpty {
                    Text("No hosts found.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.hosts) { host in
                        NavigationLink {
                            SSHConfigHostDetailView(host: host)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(host.hostAlias)
                                    .font(TermexDesign.Typography.rowTitle)
                                Text("\(host.user ?? "?")@\(host.hostName):\(host.port ?? 22)")
                                    .font(TermexDesign.Typography.body)
                                    .foregroundStyle(.secondary)
                            }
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
