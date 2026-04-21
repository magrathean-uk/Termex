import SwiftData
import SwiftUI
import os

func makeSnippetDuplicate(from snippet: Snippet) -> Snippet {
    Snippet(
        name: snippet.name.isEmpty ? "" : "\(snippet.name) Copy",
        command: snippet.command
    )
}

struct SnippetsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Snippet.createdAt, order: .reverse) private var snippets: [Snippet]

    var onSelect: ((String) -> Void)? = nil

    @State private var showingAddSheet = false
    @State private var editingSnippet: Snippet?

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
                    .accessibilityIdentifier("snippets.add")
                }
            }
            .sheet(isPresented: $showingAddSheet) {
                SnippetEditorView()
            }
            .sheet(item: $editingSnippet) { snippet in
                SnippetEditorView(snippet: snippet)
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
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                duplicate(snippet)
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                editingSnippet = snippet
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                editingSnippet = snippet
            } label: {
                Label("Edit", systemImage: "pencil")
            }

            Button {
                duplicate(snippet)
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
        }
    }

    private func duplicate(_ snippet: Snippet) {
        let duplicate = makeSnippetDuplicate(from: snippet)
        modelContext.insert(duplicate)
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to duplicate snippet: \(error.localizedDescription, privacy: .private)")
        }
    }
}

struct SnippetEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    private let snippet: Snippet?
    @State private var name = ""
    @State private var command = ""

    init(snippet: Snippet? = nil) {
        self.snippet = snippet
        _name = State(initialValue: snippet?.name ?? "")
        _command = State(initialValue: snippet?.command ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Snippet") {
                    TextField("Name (optional)", text: $name)
                        .accessibilityIdentifier("snippetEditor.name")
                    TextField("Command", text: $command)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("snippetEditor.command")
                }
            }
            .navigationTitle(snippet == nil ? "Add Snippet" : "Edit Snippet")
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
                    .accessibilityIdentifier("snippetEditor.save")
                }
            }
        }
    }

    private func save() {
        if let snippet {
            snippet.name = name
            snippet.command = command
        } else {
            let snippet = Snippet(name: name, command: command)
            modelContext.insert(snippet)
        }
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to save snippet: \(error.localizedDescription, privacy: .private)")
            return
        }
        dismiss()
    }
}
