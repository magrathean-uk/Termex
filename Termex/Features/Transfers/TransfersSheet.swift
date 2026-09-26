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
        VStack(spacing: 0) {
            transfersHeader

            List {
                if activeRecords.isEmpty && recentRecords.isEmpty {
                    ContentUnavailableView(
                        "No Transfers",
                        systemImage: "arrow.up.arrow.down",
                        description: Text("Uploads and downloads will appear here.")
                    )
                    .transition(.opacity)
                } else {
                    Section("Active") {
                        if activeRecords.isEmpty {
                            Text("No active transfers")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(activeRecords) { record in
                                TransferRowView(
                                    registry: registry,
                                    record: record,
                                    onCancel: { engine(for: record)?.cancel(recordID: record.id) },
                                    onRetry: { engine(for: record)?.retry(record) },
                                    onReveal: { engine(for: record)?.reveal(record) }
                                )
                                .transition(
                                    .asymmetric(
                                        insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                                        removal: .opacity.combined(with: .move(edge: .leading))
                                    )
                                )
                            }
                        }
                    }

                    Section("Recent") {
                        if recentRecords.isEmpty {
                            Text("No recent transfers")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(recentRecords.prefix(50)) { record in
                                TransferRowView(
                                    registry: registry,
                                    record: record,
                                    onCancel: {},
                                    onRetry: { engine(for: record)?.retry(record) },
                                    onReveal: { engine(for: record)?.reveal(record) }
                                )
                                .transition(
                                    .opacity.combined(with: .move(edge: .top))
                                )
                            }
                        }
                    }
                }
            }
            .animation(TermexDesign.Motion.standard, value: activeRecords.map(\.id))
            .animation(TermexDesign.Motion.standard, value: recentRecords.map(\.id))
        }
    }

    private var transfersHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Transfers")
                .font(TermexDesign.Typography.display)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("transfers.title")

            Button("Done") {
                dismiss()
            }
            .font(TermexDesign.Typography.action)
            .buttonStyle(.plain)
            .accessibilityIdentifier("transfers.done")
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 10)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var activeRecords: [TransferRecord] {
        filtered(registry.activeAcrossAllServers + TransferUITestFixtures.active)
    }

    private var recentRecords: [TransferRecord] {
        filtered(registry.recentAcrossAllServers + TransferUITestFixtures.recent)
    }

    private func filtered(_ records: [TransferRecord]) -> [TransferRecord] {
        records.filter { TransferUITestFixtures.includes($0, serverFilter: serverFilter) }
    }

    private func engine(for record: TransferRecord) -> TransferEngine? {
        registry.engineList.first { $0.serverID == record.serverID }
    }
}
