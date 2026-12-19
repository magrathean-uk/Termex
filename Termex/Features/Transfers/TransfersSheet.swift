import SwiftUI

struct TransfersSheet: View {
    var registry: TransferEngineRegistry
    let serverFilter: String?
    @Environment(\.dismiss) private var dismiss

    init(registry: TransferEngineRegistry, serverFilter: String? = nil) {
        self.registry = registry
        self.serverFilter = serverFilter
    }

    var body: some View {
        NavigationStack {
            List {
                if inProgressRecords.isEmpty && attentionRecords.isEmpty && recentRecords.isEmpty {
                    ContentUnavailableView(
                        "No Transfers",
                        systemImage: "arrow.up.arrow.down",
                        description: Text("Uploads and downloads will appear here.")
                    )
                    .transition(.opacity)
                } else {
                    Section("In Progress") {
                        if inProgressRecords.isEmpty {
                            Text("No transfers in progress")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(inProgressRecords) { record in
                                row(for: record)
                                    .transition(
                                        .asymmetric(
                                            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                                            removal: .opacity.combined(with: .move(edge: .leading))
                                        )
                                    )
                            }
                        }
                    }

                    if !attentionRecords.isEmpty {
                        Section("Needs Attention") {
                            ForEach(attentionRecords) { record in
                                row(for: record)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }

                    Section("Recent") {
                        if recentRecords.isEmpty {
                            Text("No recent transfers")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(recentRecords.prefix(50)) { record in
                                row(for: record)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }
                }
            }
            .animation(TermexDesign.Motion.standard, value: inProgressRecords.map(\.id))
            .animation(TermexDesign.Motion.standard, value: attentionRecords.map(\.id))
            .animation(TermexDesign.Motion.standard, value: recentRecords.map(\.id))
            .navigationTitle("Transfers")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .accessibilityIdentifier("transfers.done")
                }
            }
        }
    }

    private var inProgressRecords: [TransferRecord] {
        TransferClassification.inProgress(allRecords)
            .sorted { $0.createdAt < $1.createdAt }
    }

    private var attentionRecords: [TransferRecord] {
        TransferClassification.needsAttention(allRecords)
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    private var recentRecords: [TransferRecord] {
        TransferClassification.recent(allRecords)
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    /// Both engine lists, because paused, resumable and failed rows live in
    /// `recent` while retrying ones are in `active`. Server filtering applies
    /// to all of them.
    private var allRecords: [TransferRecord] {
        filtered(
            registry.activeAcrossAllServers + registry.recentAcrossAllServers
                + TransferUITestFixtures.active + TransferUITestFixtures.recent
        )
    }

    private func row(for record: TransferRecord) -> some View {
        TransferRowView(
            registry: registry,
            record: record,
            onCancel: { engine(for: record)?.cancel(recordID: record.id) },
            onRetry: { engine(for: record)?.retry(record) }
        )
    }

    private func filtered(_ records: [TransferRecord]) -> [TransferRecord] {
        records.filter { TransferUITestFixtures.includes($0, serverFilter: serverFilter) }
    }

    private func engine(for record: TransferRecord) -> TransferEngine? {
        registry.engineList.first { $0.serverID == record.serverID }
    }
}
