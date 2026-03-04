import SwiftData
import SwiftUI
import os

struct SnippetsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Snippet.createdAt, order: .reverse) private var snippets: [Snippet]

    var onSelect: ((String) -> Void)? = nil

    @State private var showingAddSheet = false

    var body: some View {
        NavigationStack {
            List {
                if snippets.isEmpty {
                    Text("No snippets yet. Tap + to add one.")
                        .foregroundStyle(.secondary)
                } else {
                    if let onSelect {
                        ForEach(snippets) { snippet in
                            Button {
                                onSelect(snippet.command)
                                dismiss()
                            } label: {
                                snippetRow(for: snippet)
                            }
                        }
                        .onDelete(perform: deleteSnippets)
                    } else {
                        ForEach(snippets) { snippet in
                            snippetRow(for: snippet)
                        }
                        .onDelete(perform: deleteSnippets)
                    }
                }
            }
            .navigationTitle("Snippets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if onSelect != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAddSheet) {
                AddSnippetView()
            }
        }
    }

    private func deleteSnippets(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(snippets[index])
        }
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to delete snippet: \(error.localizedDescription, privacy: .private)")
        }
    }

    @ViewBuilder
    private func snippetRow(for snippet: Snippet) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(snippet.name.isEmpty ? "Untitled" : snippet.name)
                .font(.headline)
            Text(snippet.command)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct AddSnippetView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var command = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Snippet") {
                    TextField("Name (optional)", text: $name)
                    TextField("Command", text: $command)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Add Snippet")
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
                    .disabled(command.isEmpty)
                }
            }
        }
    }

    private func save() {
        let snippet = Snippet(name: name, command: command)
        modelContext.insert(snippet)
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to save snippet: \(error.localizedDescription, privacy: .private)")
            return
        }
        dismiss()
    }
}
