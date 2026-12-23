import SwiftUI
import SwiftData
import os
import SSHCore
import UniformTypeIdentifiers

struct KnownHostsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\KnownHostRecord.hostname), SortDescriptor(\KnownHostRecord.port)])
    private var knownHosts: [KnownHostRecord]
    @State private var showingImporter = false
    @State private var exportURL: URL?
    @State private var message: String?
    @State private var deleteFailure: String?

    var body: some View {
        List {
            if let message {
                Text(message)
                    .font(TermexDesign.Typography.metadata)
                    .foregroundStyle(.secondary)
            }
            if knownHosts.isEmpty {
                ContentUnavailableView(
                    "No Known Hosts",
                    systemImage: "key.horizontal",
                    description: Text("Trusted SSH hosts appear here.")
                )
            } else {
                ForEach(knownHosts) { host in
                    KeyIdentityRow(
                        name: "\(host.hostname):\(host.port)",
                        keyType: host.keyType,
                        fingerprint: host.keyFingerprint,
                        statusLines: ["Added \(host.createdAt.formatted(date: .abbreviated, time: .omitted))"]
                    )
                    .padding(.vertical, 2)
                }
                .onDelete(perform: delete)
            }
        }
        .navigationTitle("Known Hosts")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                Button {
                    exportKnownHosts()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                EditButton()
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                importKnownHosts(from: url)
            case .failure(let error):
                message = error.localizedDescription
            }
        }
        .alert(
            "Couldn't Delete Host",
            isPresented: Binding(
                get: { deleteFailure != nil },
                set: { if !$0 { deleteFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteFailure ?? "The known host could not be removed.")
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

    private func delete(at offsets: IndexSet) {
        let removed = offsets.map { (hostname: knownHosts[$0].hostname, port: knownHosts[$0].port) }
        for index in offsets {
            let host = knownHosts[index]
            modelContext.delete(host)
        }
        do {
            try modelContext.save()
            // An open connection would let new sessions in without a check of the host key.
            Task {
                for host in removed {
                    await SSHClient.shared.retireConnections(hostname: host.hostname, port: host.port)
                }
            }
            message = "New sessions check the host key again. Sessions that are already open stay connected until you close them."
        } catch {
            // Roll back so the rows that failed to delete reappear.
            modelContext.rollback()
            Log.general.error("Failed to save known hosts: \(error.localizedDescription, privacy: .private)")
            deleteFailure = error.localizedDescription
        }
    }

    private func importKnownHosts(from url: URL) {
        do {
            let access = url.startAccessingSecurityScopedResource()
            defer {
                if access {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let text = try Self.knownHostsText(at: url)
            let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: modelContext)
            message = summary.message
        } catch {
            message = error.localizedDescription
        }
    }

    /// Without a leading byte order mark. It is no whitespace, so the first line would lose its
    /// meaning, which matters most when that line revokes a key.
    nonisolated static func knownHostsText(at url: URL) throws -> String {
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private func exportKnownHosts() {
        do {
            let text = KnownHostsImportExport.exportKnownHosts(knownHosts)
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("TermexExports", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("known_hosts")
            try text.write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
            message = KnownHostsImportExport.exportNotice(for: knownHosts)
        } catch {
            message = error.localizedDescription
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}
