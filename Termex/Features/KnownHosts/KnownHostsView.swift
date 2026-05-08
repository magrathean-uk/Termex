import SwiftUI
import SwiftData
import os
import UniformTypeIdentifiers

struct KnownHostsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\KnownHostRecord.hostname), SortDescriptor(\KnownHostRecord.port)])
    private var knownHosts: [KnownHostRecord]
    @State private var showingImporter = false
    @State private var exportURL: URL?
    @State private var message: String?

    var body: some View {
        List {
            if let message {
                Text(message)
                    .font(.footnote)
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(host.hostname):\(host.port)")
                            .font(.headline)
                        Text("\(host.keyType) • \(host.keyFingerprint)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Added \(host.createdAt.formatted(date: .numeric, time: .omitted))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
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
        for index in offsets {
            let host = knownHosts[index]
            modelContext.delete(host)
        }
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to save known hosts: \(error.localizedDescription, privacy: .private)")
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
            let text = try String(contentsOf: url, encoding: .utf8)
            let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: modelContext)
            message = "Imported \(summary.imported), updated \(summary.updated), skipped \(summary.skipped)."
        } catch {
            message = error.localizedDescription
        }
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
