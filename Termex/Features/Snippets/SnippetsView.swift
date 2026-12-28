import os
import SwiftData
import SwiftUI
import TerminalKit

/// The text to send. It ends with a carriage return, the terminal's Return key, only when the snippet
/// presses Enter; otherwise it is only typed and no character in it is one.
func snippetPayload(
    command: String,
    insertMode: SnippetInsertMode,
    sendMode: SnippetSendMode
) -> String {
    snippetSendsEnter(insertMode: insertMode, sendMode: sendMode) ? command + "\r" : snippetTypedText(command)
}

/// Text that is only typed at the prompt: escape sequences and control characters are dropped, because
/// they would act as keys. Tabs and line breaks stay, each break as a line feed.
func snippetTypedText(_ text: String) -> String {
    let lines = String(text.map { (character: Character) -> Character in
        character == "\r\n" || character == "\r" ? "\n" : character
    })
    return String(decoding: PasteSanitizer.sanitize(Array(lines.utf8)[...]), as: UTF8.self)
}

/// The bytes of a payload for one session. Typed text with a line break goes as a paste: when the program
/// there takes bracketed pastes, the break does not act as Enter.
func snippetBytes(for payload: String, bracketedPaste: Bool) -> [UInt8] {
    let bytes = Array(payload.utf8)
    guard bytes.contains(0x0A), bytes.last != 0x0D else { return bytes }
    return BracketedPaste.encodePaste(payload, bracketed: bracketedPaste)
}

/// Whether a snippet that is only typed would still run its lines: the program there does not take bracketed
/// pastes, and nothing holds the text back.
func typedSnippetRunsLines(
    command: String,
    insertMode: SnippetInsertMode,
    sendMode: SnippetSendMode,
    bracketedPaste: Bool,
    forceLineMode: Bool
) -> Bool {
    guard !snippetSendsEnter(insertMode: insertMode, sendMode: sendMode), !bracketedPaste, !forceLineMode else {
        return false
    }
    return snippetTypedText(command).contains("\n")
}

/// Whether the user has to see the snippet before it goes to this session: it needs values, or its lines would
/// run although it is only typed.
@MainActor
func snippetAsksFirst(_ snippet: Snippet, in viewModel: TerminalSessionViewModel) -> Bool {
    SnippetPlaceholders.hasPlaceholders(snippet.command) || typedSnippetRunsLines(
        command: snippet.command,
        insertMode: snippet.insertMode,
        sendMode: snippet.sendMode,
        bracketedPaste: viewModel.terminalController.isBracketedPasteModeActive,
        forceLineMode: viewModel.runtimeSettings.forceLineMode
    )
}

/// The text of a snippet for the screen: a control character or one that reorders text is made visible.
func snippetVisibleText(_ text: String) -> String {
    var output = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        let isControl = scalar.properties.generalCategory == .control && !"\t\n\r".unicodeScalars.contains(scalar)
        output.append(isControl || scalar.properties.isBidiControl ? "\u{FFFD}" : scalar)
    }
    return String(output)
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

/// Whether the snippet will press Enter (or Control-M) after the text.
func snippetSendsEnter(insertMode: SnippetInsertMode, sendMode: SnippetSendMode) -> Bool {
    insertMode == .send && sendMode != .none
}

/// "Run" when the payload ends with Enter, otherwise "Insert".
func snippetActionLabel(insertMode: SnippetInsertMode, sendMode: SnippetSendMode) -> String {
    snippetSendsEnter(insertMode: insertMode, sendMode: sendMode) ? "Run" : "Insert"
}

/// A named pane that may receive snippet text. `id` is the server id of the pane.
struct SnippetRecipient: Identifiable, Equatable {
    let id: UUID
    let label: String
    /// The session that the pane showed when it was offered. Only the workspace compares it; a terminal on its
    /// own sends to the session it holds.
    var session: SnippetSession?
}

/// Tells the session of a server from a later one of the same server.
struct SnippetSession: Equatable {
    /// The store's end count of the server. It rises when the session is removed.
    let endCount: Int
    /// Rises when a reconnect starts another shell, but not when it returns to the same tmux session.
    let shellGeneration: UInt64
}

/// Who a snippet goes to. Chosen in the confirmation sheet, never inferred at send time.
enum SnippetDeliveryScope: Hashable {
    case pane(UUID)
    case allConnected
}

/// A recipient resolved to something that can be sent to.
struct SnippetDeliveryTarget {
    let id: UUID
    let label: String
    let target: any SnippetDispatchTarget
}

struct SnippetDeliveryReport: Equatable {
    var sentLabels: [String]
    var skippedLabels: [String]

    var sentCount: Int { sentLabels.count }
    var skippedCount: Int { skippedLabels.count }
    var isComplete: Bool { skippedLabels.isEmpty && !sentLabels.isEmpty }

    var summary: String {
        if sentLabels.isEmpty {
            if skippedLabels.isEmpty {
                return "There is no session to send to. Open a session and try again."
            }
            return "Nothing was sent. Not connected, moved, closed or restarted: \(skippedLabels.joined(separator: ", ")). Check the terminal and try again."
        }
        let sent = "Sent to \(sentLabels.count) \(sentLabels.count == 1 ? "session" : "sessions") (\(sentLabels.joined(separator: ", ")))."
        guard !skippedLabels.isEmpty else { return sent }
        return "\(sent) Skipped \(skippedLabels.count) not connected, moved, closed or restarted (\(skippedLabels.joined(separator: ", ")))."
    }
}

/// Sends `payload` to each recipient that is still connected and reports the rest as skipped.
func deliverSnippetPayload(
    _ payload: String,
    to recipients: [SnippetDeliveryTarget]
) -> SnippetDeliveryReport {
    var report = SnippetDeliveryReport(sentLabels: [], skippedLabels: [])
    var delivered = Set<UUID>()
    for recipient in recipients {
        // A duplicated id must not receive the text twice.
        guard delivered.insert(recipient.id).inserted else { continue }
        if recipient.target.isConnected {
            recipient.target.sendSnippetPayload(payload)
            report.sentLabels.append(recipient.label)
        } else {
            report.skippedLabels.append(recipient.label)
        }
    }
    return report
}

/// Pane ids a scope covers, from the recipients captured when the sheet opened.
func snippetRecipientIDs(for scope: SnippetDeliveryScope, in recipients: [SnippetRecipient]) -> [UUID] {
    switch scope {
    case .pane(let id):
        return [id]
    case .allConnected:
        return recipients.map(\.id)
    }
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
    @State private var searchText = ""
    @State private var changeError: ChangeError?

    /// A change that could not be stored and was taken back.
    private struct ChangeError {
        let title: String
        let message: String
    }

    private var filteredSnippets: [Snippet] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return snippets }
        return snippets.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.command.localizedCaseInsensitiveContains(query)
        }
    }

    /// Has no navigation stack of its own: the library pushes this view, and a sheet wraps it in one.
    var body: some View {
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
            .alert(changeError?.title ?? "Could Not Save", isPresented: Binding(
                get: { changeError != nil },
                set: { if !$0 { changeError = nil } }
            )) {
                Button("OK", role: .cancel) { changeError = nil }
            } message: {
                Text(changeError?.message ?? "Please try again.")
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
            ForEach(filteredSnippets) { snippet in
                snippetRow(for: snippet)
            }
            .onMove(perform: moveSnippets)
        }
    }

    private func delete(_ snippet: Snippet) {
        do {
            try StartupSnippetCopies.update(for: snippet, to: nil, in: modelContext)
            modelContext.delete(snippet)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            Log.general.error("Failed to delete snippet: \(error.localizedDescription, privacy: .private)")
            changeError = ChangeError(title: "Could Not Delete Snippet", message: error.localizedDescription)
        }
    }

    private func moveSnippets(from source: IndexSet, to destination: Int) {
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = reorderedSnippets(snippets, from: source, to: destination)
        do {
            try modelContext.save()
        } catch {
            // Otherwise a later save would store the order that the list no longer shows.
            modelContext.rollback()
            Log.general.error("Failed to reorder snippets: \(error.localizedDescription, privacy: .private)")
            changeError = ChangeError(title: "Could Not Move Snippet", message: error.localizedDescription)
        }
    }

    /// A tap picks the snippet for the terminal that asked for one; in the library it opens the editor.
    private func snippetRow(for snippet: Snippet) -> some View {
        Button {
            if let onSelect {
                onSelect(snippet)
                dismiss()
            } else {
                editingSnippet = snippet
            }
        } label: {
            TermexRowLabel(
                snippet.name.isEmpty ? "Untitled" : snippet.name,
                subtitle: "\(snippet.insertMode.label) · \(snippet.sendMode.label) · \(snippet.command)"
            )
        }
            .foregroundStyle(.primary)
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button {
                    duplicate(snippet)
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }
                .tint(.blue)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    delete(snippet)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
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

                Button(role: .destructive) {
                    delete(snippet)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
    }

    private func duplicate(_ snippet: Snippet) {
        let duplicate = makeSnippetDuplicate(from: snippet)
        modelContext.insert(duplicate)
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            Log.general.error("Failed to duplicate snippet: \(error.localizedDescription, privacy: .private)")
            changeError = ChangeError(title: "Could Not Duplicate Snippet", message: error.localizedDescription)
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
    @State private var saveError: String?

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
                Section {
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
                } header: {
                    Text("Snippet")
                } footer: {
                    Text(verbatim: placeholderNote)
                        .accessibilityIdentifier("snippetEditor.placeholders")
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
            .plainPunctuationInCommandFields()
            .alert("Could Not Save Snippet", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "Please try again.")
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

    /// What the double braces in the command mean, so that a template is not taken for a value or the reverse.
    private var placeholderNote: String {
        let names = SnippetPlaceholders.names(in: command)
        if names.isEmpty {
            return "Write {{name}} where Termex should ask for a value. Other braces, such as {{.Names}}, are sent as written."
        }
        return "Asks before sending for: \(names.joined(separator: ", ")). To send the braces as written, put a backslash before them: \\{{\(names[0])}}."
    }

    private func generateCommand() {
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
        do {
            if let snippet {
                try StartupSnippetCopies.update(for: snippet, to: command, in: modelContext)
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
            try modelContext.save()
        } catch {
            modelContext.rollback()
            Log.general.error("Failed to save snippet: \(error.localizedDescription, privacy: .private)")
            saveError = error.localizedDescription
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
