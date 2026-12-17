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

    init(workplace: Workplace? = nil) {
        self._workplace = State(initialValue: workplace)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Workplace Details") {
                    TextField("Workplace Name", text: $name)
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
            }
            .navigationTitle(workplace == nil ? "New Workplace" : "Edit Workplace")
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
            .onAppear {
                if let workplace {
                    name = workplace.name
                    selectedServerIDs = Set(workplace.serverIDs)
                }
            }
        }
    }

    private func save() {
        if let workplace {
            workplace.name = name
            workplace.serverIDs = Array(selectedServerIDs)
        } else {
            let newWorkplace = Workplace(name: name)
            newWorkplace.serverIDs = Array(selectedServerIDs)
            modelContext.insert(newWorkplace)
        }
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to save workplace: \(error.localizedDescription, privacy: .private)")
            return
        }
        dismiss()
    }

    private func toggleSelection(for server: ServerProfile) {
        if selectedServerIDs.contains(server.id) {
            selectedServerIDs.remove(server.id)
        } else {
            selectedServerIDs.insert(server.id)
        }
    }
}
