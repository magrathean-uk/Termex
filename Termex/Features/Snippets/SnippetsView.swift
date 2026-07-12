import os
import SwiftData
import SwiftUI

func snippetPayload(
    command: String,
    insertMode: SnippetInsertMode,
    sendMode: SnippetSendMode
) -> String {
    var payload = command
    guard insertMode == .send else { return payload }
    switch sendMode {
    case .none:
        return payload
    case .enter:
        payload += "\n"
    case .controlM:
        payload += "\r"
    }
    return payload
}

func reorderedSnippets(_ snippets: [Snippet], from source: IndexSet, to destination: Int) -> [Snippet] {
    var ordered = snippets
    ordered.move(fromOffsets: source, toOffset: destination)
    for (index, snippet) in ordered.enumerated() {
        snippet.sortOrder = index
    }
    return ordered
}

protocol SnippetDispatchTarget: AnyObject {
    var isConnected: Bool { get }
    func sendSnippetPayload(_ payload: String)
}

func runSnippetInAllActivePanes(
    command: String,
    targets: [any SnippetDispatchTarget],
    insertMode: SnippetInsertMode,
    sendMode: SnippetSendMode
) -> Int {
    let payload = snippetPayload(command: command, insertMode: insertMode, sendMode: sendMode)
    let activeTargets = targets.filter(\.isConnected)
    activeTargets.forEach { $0.sendSnippetPayload(payload) }
    return activeTargets.count
}

func makeSnippetDuplicate(from snippet: Snippet) -> Snippet {
    Snippet(
        name: snippet.name.isEmpty ? "" : "\(snippet.name) Copy",
        command: snippet.command,
        sortOrder: snippet.sortOrder + 1,
        insertModeRaw: snippet.insertMode.rawValue,
        sendModeRaw: snippet.sendMode.rawValue
    )
}

struct SnippetsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\Snippet.sortOrderValue), SortDescriptor(\Snippet.createdAt, order: .reverse)])
    private var snippets: [Snippet]

    var onSelect: ((Snippet) -> Void)? = nil

    @State private var showingAddSheet = false
    @State private var editingSnippet: Snippet?
    @State private var fillingSnippet: Snippet?
    @State private var searchText = ""

    private var filteredSnippets: [Snippet] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return snippets }
        return snippets.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.command.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            content
            .searchable(text: $searchText, prompt: "Search snippets")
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
            .sheet(item: $fillingSnippet) { snippet in
                SnippetFillSheet(command: snippet.command) { filled in
                    let transient = Snippet(
                        name: snippet.name,
                        command: filled,
                        sortOrder: snippet.sortOrder,
                        insertModeRaw: snippet.insertMode.rawValue,
                        sendModeRaw: snippet.sendMode.rawValue
                    )
                    onSelect?(transient)
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if snippets.isEmpty {
            ContentUnavailableView {
                Label("No Snippets Yet", systemImage: "chevron.left.forwardslash.chevron.right")
            } description: {
                Text("Save commands you run often and fire them into any session with a single tap.")
            } actions: {
                Button {
                    showingAddSheet = true
                } label: {
                    Label("Add Snippet", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("snippets.addFromEmpty")
            }
        } else if filteredSnippets.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            snippetList
        }
    }

    private var snippetList: some View {
        List {
            if let onSelect {
                ForEach(filteredSnippets) { snippet in
                    Button {
                        if SnippetPlaceholders.hasPlaceholders(snippet.command) {
                            fillingSnippet = snippet
                        } else {
                            onSelect(snippet)
                            dismiss()
                        }
                    } label: {
                        snippetRow(for: snippet)
                    }
                }
                .onDelete(perform: deleteSnippets)
                .onMove(perform: moveSnippets)
            } else {
                ForEach(filteredSnippets) { snippet in
                    snippetRow(for: snippet)
                }
                .onDelete(perform: deleteSnippets)
                .onMove(perform: moveSnippets)
            }
        }
    }

    private func deleteSnippets(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(filteredSnippets[index])
        }
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to delete snippet: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func moveSnippets(from source: IndexSet, to destination: Int) {
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = reorderedSnippets(snippets, from: source, to: destination)
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to reorder snippets: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func snippetRow(for snippet: Snippet) -> some View {
        TermexRowLabel(
            snippet.name.isEmpty ? "Untitled" : snippet.name,
            subtitle: "\(snippet.insertMode.label) · \(snippet.sendMode.label) · \(snippet.command)"
        )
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
    @State private var insertMode: SnippetInsertMode = .send
    @State private var sendMode: SnippetSendMode = .enter
    @State private var nlPrompt = ""
    @State private var generating = false
    @State private var generationError: String?

    init(snippet: Snippet? = nil) {
        self.snippet = snippet
        _name = State(initialValue: snippet?.name ?? "")
        _command = State(initialValue: snippet?.command ?? "")
        _insertMode = State(initialValue: snippet?.insertMode ?? .send)
        _sendMode = State(initialValue: snippet?.sendMode ?? .enter)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Snippet") {
                    TextField("Name (optional)", text: $name)
                        .accessibilityIdentifier("snippetEditor.name")
                    TextField("Command", text: $command, axis: .vertical)
                        .lineLimit(4...8)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("snippetEditor.command")
                    Picker("Mode", selection: $insertMode) {
                        ForEach(SnippetInsertMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    Picker("Send", selection: $sendMode) {
                        ForEach(SnippetSendMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                }

                if OnDeviceAssistant.isAvailable {
                    Section {
                        TextField("Describe what you want to do", text: $nlPrompt, axis: .vertical)
                            .lineLimit(1...3)
                            .accessibilityIdentifier("snippetEditor.nlPrompt")
                        Button {
                            generateCommand()
                        } label: {
                            HStack {
                                Label("Generate command", systemImage: "sparkles")
                                if generating {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(nlPrompt.trimmingCharacters(in: .whitespaces).isEmpty || generating)
                        if let generationError {
                            Text(generationError)
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.red)
                        }
                    } header: {
                        Text("On-device AI")
                    } footer: {
                        Text("Generated locally on your device. Review before saving.")
                    }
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

    private func generateCommand() {
        guard SubscriptionManager.shared.isEntitled(to: .snippets) else {
            PaywallPresenter.shared.requestUpgrade(for: .snippets)
            return
        }
        let request = nlPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        generating = true
        generationError = nil
        Task {
            defer { generating = false }
            do {
                command = try await OnDeviceAssistant.generateCommand(from: request)
            } catch {
                generationError = "Couldn't generate a command. \(error.localizedDescription)"
            }
        }
    }

    private func save() {
        if let snippet {
            snippet.name = name
            snippet.command = command
            snippet.insertMode = insertMode
            snippet.sendMode = sendMode
        } else {
            let snippet = Snippet(
                name: name,
                command: command,
                sortOrder: nextSortOrder(),
                insertModeRaw: insertMode.rawValue,
                sendModeRaw: sendMode.rawValue
            )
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

    private func nextSortOrder() -> Int {
        let descriptor = FetchDescriptor<Snippet>()
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        return (existing.map(\.sortOrder).max() ?? -1) + 1
    }
}
