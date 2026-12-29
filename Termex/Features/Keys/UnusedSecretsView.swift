import SwiftData
import SwiftUI

/// Lists stored secrets without a server or key, so that they can be deleted without wiping the app.
struct UnusedSecretsView: View {
    @Environment(\.modelContext) private var modelContext

    private struct Row: Identifiable {
        let id: String
        let title: String
        let detail: String?
        let created: Date?
    }

    @State private var rows: [Row] = []
    @State private var isWaitingForRecords = true
    @State private var loadError: String?
    @State private var pendingDeletion: Set<String>?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let loadError {
                ContentUnavailableView {
                    Label("Could Not List Unused Secrets", systemImage: "exclamationmark.shield")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { reload() }
                }
            } else if isWaitingForRecords {
                Text("Some of your servers and keys may not have arrived here yet, from iCloud or from an earlier version of Termex. Unused secrets are listed when they have.")
                    .foregroundStyle(.secondary)
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label("No Unused Secrets", systemImage: "checkmark.shield")
                } description: {
                    Text("Every stored password and key belongs to a server or key.")
                }
            } else {
                Section {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title)
                                .font(TermexDesign.Typography.rowTitle)
                            if let detail = row.detail {
                                Text(detail)
                                    .font(TermexDesign.Typography.metadata.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if let created = row.created {
                                Text("Stored on \(created.formatted(date: .abbreviated, time: .shortened))")
                                    .font(TermexDesign.Typography.chromeMeta)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDeletion = [row.id]
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } footer: {
                    Text(
                        "These secrets are on this device, but no saved server or key uses them. This happens when an entry was deleted on another device or when Termex was reinstalled. If your servers and keys are in iCloud, turn on iCloud sync before you delete anything here."
                    )
                }
                Section {
                    Button("Delete All", role: .destructive) {
                        pendingDeletion = Set(rows.map(\.id))
                    }
                }
            }
        }
        .navigationTitle("Unused Secrets")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .confirmationDialog(
            pendingDeletion.map { $0.count == 1 ? "Delete this secret?" : "Delete \($0.count) secrets?" } ?? "Delete secrets?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { ids in
            Button("Delete", role: .destructive) { delete(ids) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("A private key may exist only here. This cannot be undone.")
        }
        .alert("Could Not Delete", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
    }

    private func reload() {
        do {
            let found = try UnusedSecrets.find(in: modelContext)
            loadError = nil
            isWaitingForRecords = found == nil
            rows = (found ?? []).map { secret in
                let description = UnusedSecrets.describe(secret)
                return Row(id: secret.id, title: description.title, detail: description.detail, created: secret.created)
            }
        } catch {
            rows = []
            loadError = error.localizedDescription
        }
    }

    private func delete(_ ids: Set<String>) {
        pendingDeletion = nil
        do {
            try UnusedSecrets.delete(ids, in: modelContext)
            reload()
        } catch {
            reload()
            errorMessage = error.localizedDescription
        }
    }
}
