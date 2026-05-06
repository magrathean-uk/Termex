import SwiftUI
import SwiftData
import os

struct KnownHostsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\KnownHostRecord.hostname), SortDescriptor(\KnownHostRecord.port)])
    private var knownHosts: [KnownHostRecord]

    var body: some View {
        List {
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
            EditButton()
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
}
