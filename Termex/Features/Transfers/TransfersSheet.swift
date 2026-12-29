import SwiftData
import SwiftUI

struct TransfersSheet: View {
    var registry: TransferEngineRegistry
    let serverFilter: String?
    /// Opens a server after the sheet has closed, for transfers that need its connection to go on.
    let onOpenServer: ((ServerProfile) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var savedRecords: [TransferRecord]
    @Query private var servers: [ServerProfile]
    @State private var confirmingCancelAll = false
    @State private var removalError: String?
    @State private var removedDetachedIDs: Set<UUID> = []

    init(
        registry: TransferEngineRegistry,
        serverFilter: String? = nil,
        onOpenServer: ((ServerProfile) -> Void)? = nil
    ) {
        self.registry = registry
        self.serverFilter = serverFilter
        self.onOpenServer = onOpenServer
    }

    var body: some View {
        NavigationStack {
            List {
                if inProgressRecords.isEmpty && attentionRecords.isEmpty && recentRecords.isEmpty && detachedRecords.isEmpty {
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
                                        reduceMotion ? .opacity : .asymmetric(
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
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }

                    if !detachedRecords.isEmpty {
                        Section("Not Connected") {
                            ForEach(detachedRecords) { record in
                                detachedRow(for: record)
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
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : TermexDesign.Motion.standard, value: inProgressRecords.map(\.id))
            .animation(reduceMotion ? nil : TermexDesign.Motion.standard, value: attentionRecords.map(\.id))
            .animation(reduceMotion ? nil : TermexDesign.Motion.standard, value: recentRecords.map(\.id))
            .navigationTitle("Transfers")
            .screenTitleStyle()
            .toolbar {
                if !cancellableRecords.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel All", role: .destructive) {
                            confirmingCancelAll = true
                        }
                        .accessibilityIdentifier("transfers.cancelAll")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .accessibilityIdentifier("transfers.done")
                }
            }
            .confirmationDialog("Cancel all transfers?", isPresented: $confirmingCancelAll, titleVisibility: .visible) {
                Button("Cancel All", role: .destructive) { cancelAll() }
                Button("Keep Transfers", role: .cancel) {}
            } message: {
                Text("This cancels every waiting, running and paused transfer in this list.")
            }
            .alert("Could Not Remove Transfer", isPresented: Binding(
                get: { removalError != nil },
                set: { if !$0 { removalError = nil } }
            )) {
                Button("OK", role: .cancel) { removalError = nil }
            } message: {
                Text(removalError ?? "Please try again.")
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

    /// Left over from an earlier launch, and not loaded until their server is connected.
    private var detachedRecords: [TransferRecord] {
        filtered(registry.transfersWithoutEngine(in: savedRecords))
            .filter { !removedDetachedIDs.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func detachedRow(for record: TransferRecord) -> some View {
        let server = servers.first { $0.id.uuidString == record.serverID }
        return VStack(alignment: .leading, spacing: 7) {
            Label(
                TransferRowView.fileName(of: record),
                systemImage: record.kind == .upload ? "arrow.up.doc" : "arrow.down.doc"
            )
            .font(TermexDesign.Typography.rowTitle)
            .lineLimit(1)
            .truncationMode(.middle)
            Text(Self.detachedExplanation(for: record, serverName: server?.displayName))
                .font(TermexDesign.Typography.metadata)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer(minLength: 8)
                if server == nil {
                    Button("Remove", role: .destructive) {
                        removeDetached(record)
                    }
                    .buttonStyle(.borderless)
                } else if let server, let onOpenServer {
                    Button("Open Server") {
                        dismiss()
                        onOpenServer(server)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func removeDetached(_ record: TransferRecord) {
        do {
            if try registry.removeDetachedTransfer(id: record.id, in: modelContext.container) {
                removedDetachedIDs.insert(record.id)
            }
        } catch {
            removalError = "\(TransferRowView.fileName(of: record)) could not be removed. Please try again."
        }
    }

    static func detachedExplanation(for record: TransferRecord, serverName: String?) -> String {
        let result = record.state == .failed ? "This transfer failed." : "This transfer did not finish."
        guard let serverName else { return result + " Its server is not saved in Termex, so it can't continue." }
        return result + (record.state == .failed
            ? " Connect to \(serverName) to try again."
            : " Connect to \(serverName) to continue it.")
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

    private var cancellableRecords: [TransferRecord] {
        TransferClassification.unique(allRecords).filter { TransferClassification.canCancel($0.state) }
    }

    private func cancelAll() {
        let records = cancellableRecords
        // Stops each queue in one step. It leaves paused transfers alone, so those follow one by one.
        for engine in registry.engineList where records.contains(where: { $0.serverID == engine.serverID }) {
            engine.cancelAll()
        }
        for record in records where TransferClassification.canCancel(record.state) {
            engine(for: record)?.cancel(recordID: record.id)
        }
    }

    private func row(for record: TransferRecord) -> some View {
        TransferRowView(
            record: record,
            onCancel: { engine(for: record)?.cancel(recordID: record.id) },
            onRetry: { engine(for: record)?.retry(record) },
            onRemove: { engine(for: record)?.remove(recordID: record.id) }
        )
    }

    private func filtered(_ records: [TransferRecord]) -> [TransferRecord] {
        records.filter { TransferUITestFixtures.includes($0, serverFilter: serverFilter) }
    }

    private func engine(for record: TransferRecord) -> TransferEngine? {
        registry.engineList.first { $0.serverID == record.serverID }
    }
}
