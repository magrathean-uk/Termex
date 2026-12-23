import SwiftData
import SwiftUI
import os

struct EditWorkplaceView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State var workplace: Workplace?
    @Query(sort: \ServerProfile.name) private var allServers: [ServerProfile]

    @State private var name: String = ""
    @State private var selectedServerIDs: Set<UUID> = []
    /// Saved member order, followed by servers ticked in this session in tap order.
    @State private var orderedServerIDs: [UUID] = []
    @State private var saveError: String?

    init(workplace: Workplace? = nil) {
        self._workplace = State(initialValue: workplace)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Workspace Details") {
                    TextField("Workspace Name", text: $name)
                        .textContentType(.none)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                }

                Section("Servers") {
                    if allServers.isEmpty {
                        Text("No servers available.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(allServers) { server in
                            Button {
                                toggleSelection(for: server)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(server.displayName)
                                            .font(TermexDesign.Typography.rowTitle)
                                            .foregroundStyle(.primary)
                                        Text("\(server.username)@\(server.hostname)")
                                            .font(TermexDesign.Typography.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedServerIDs.contains(server.id) {
                                        Image(systemName: "checkmark")
                                            .fontWeight(.semibold)
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            .accessibilityValue(selectedServerIDs.contains(server.id) ? "Selected" : "Not selected")
                        }
                    }
                }

                if !unavailableServerIDs.isEmpty {
                    Section {
                        ForEach(unavailableServerIDs, id: \.self) { id in
                            HStack {
                                Label("Unavailable Server", systemImage: "exclamationmark.triangle")
                                Spacer()
                                Button("Remove", role: .destructive) { selectedServerIDs.remove(id) }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("workplace.removeUnavailable")
                            }
                        }
                    } header: {
                        Text("Not in Your Library")
                    } footer: {
                        Text("These servers were deleted, or have not arrived from iCloud yet.")
                    }
                }
            }
            .navigationTitle(workplace == nil ? "New Workspace" : "Edit Workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(name.isEmpty || selectedServerIDs.isEmpty)
                }
            }
            .alert("Could Not Save Workspace", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "Please try again.")
            }
            .onAppear {
                if let workplace {
                    name = workplace.name
                    selectedServerIDs = Set(workplace.serverIDs)
                    orderedServerIDs = workplace.serverIDs
                }
            }
        }
    }

    /// Members without a server in the library: deleted, or not here yet from iCloud.
    private var unavailableServerIDs: [UUID] {
        orderedServerIDs.filter { id in
            selectedServerIDs.contains(id) && !allServers.contains { $0.id == id }
        }
    }

    private func save() {
        let members = WorkplaceMembers.ordered(existing: orderedServerIDs, selected: selectedServerIDs)
        if let workplace {
            workplace.name = name
            workplace.serverIDs = members
        } else {
            let newWorkplace = Workplace(name: name)
            newWorkplace.serverIDs = members
            modelContext.insert(newWorkplace)
        }
        do {
            try modelContext.save()
        } catch {
            // Without this a second try would save the first record as well.
            modelContext.rollback()
            Log.general.error("Failed to save workplace: \(error.localizedDescription, privacy: .private)")
            saveError = error.localizedDescription
            return
        }
        dismiss()
    }

    private func toggleSelection(for server: ServerProfile) {
        if selectedServerIDs.contains(server.id) {
            selectedServerIDs.remove(server.id)
        } else {
            selectedServerIDs.insert(server.id)
            orderedServerIDs.removeAll { $0 == server.id }
            orderedServerIDs.append(server.id)
        }
    }
}
