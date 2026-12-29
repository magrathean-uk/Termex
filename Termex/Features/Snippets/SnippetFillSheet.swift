import SwiftUI

/// Final confirmation for a snippet, shared by the terminal, the command palette
/// and the workspace. It collects `{{placeholder}}` values, shows the exact text
/// that will be sent, names the recipients and states whether Enter is pressed.
/// Presented when a snippet has placeholders, when the recipient must be chosen, or when lines that are only
/// typed would run.
struct SnippetFillSheet: View {
    let command: String
    let insertMode: SnippetInsertMode
    let sendMode: SnippetSendMode
    /// Panes that can receive the text, captured when the sheet was opened.
    let recipients: [SnippetRecipient]
    let onConfirm: (_ filledCommand: String, _ scope: SnippetDeliveryScope) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String]
    @State private var scope: SnippetDeliveryScope?
    private let placeholders: [String]

    init(
        command: String,
        insertMode: SnippetInsertMode,
        sendMode: SnippetSendMode,
        recipients: [SnippetRecipient],
        defaultRecipientID: UUID?,
        onConfirm: @escaping (String, SnippetDeliveryScope) -> Void
    ) {
        self.command = command
        self.insertMode = insertMode
        self.sendMode = sendMode
        self.recipients = recipients
        self.onConfirm = onConfirm
        let names = SnippetPlaceholders.names(in: command)
        self.placeholders = names
        _values = State(initialValue: Dictionary(uniqueKeysWithValues: names.map { ($0, "") }))
        // One recipient is unambiguous. With several, only a known focused pane is
        // preselected; otherwise the user must choose.
        if recipients.count == 1 {
            _scope = State(initialValue: .pane(recipients[0].id))
        } else if let defaultRecipientID, recipients.contains(where: { $0.id == defaultRecipientID }) {
            _scope = State(initialValue: .pane(defaultRecipientID))
        } else {
            _scope = State(initialValue: nil)
        }
    }

    private var actionLabel: String {
        snippetActionLabel(insertMode: insertMode, sendMode: sendMode)
    }

    private var sendsEnter: Bool {
        snippetSendsEnter(insertMode: insertMode, sendMode: sendMode)
    }

    private var badValueNames: [String] {
        SnippetPlaceholders.namesWithLineBreaks(in: values)
    }

    /// Values that are still empty. A blank one can widen a command, for example `rm -rf /srv/{{folder}}`.
    private var blankValueNames: [String] {
        placeholders.filter { (values[$0] ?? "").isEmpty }
    }

    private var preview: String {
        let filled = SnippetPlaceholders.substitute(command, values: values)
        return sendsEnter ? filled : snippetTypedText(filled)
    }

    private var enterNote: String {
        if sendsEnter {
            return "Enter will be sent after the text."
        }
        if preview.contains(where: \.isNewline) {
            return "The text has line breaks. A shell without bracketed paste treats each one as Enter and runs the line before it."
        }
        return "Enter will not be sent. The text is only typed at the prompt."
    }

    private var canConfirm: Bool {
        scope != nil && badValueNames.isEmpty && blankValueNames.isEmpty && !recipients.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if !placeholders.isEmpty {
                    Section {
                        ForEach(placeholders, id: \.self) { name in
                            TextField(name, text: Binding(
                                get: { values[name] ?? "" },
                                set: { values[name] = $0 }
                            ))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityIdentifier("snippetFill.\(name)")
                        }
                    } header: {
                        Text("Fill in values")
                    } footer: {
                        if !badValueNames.isEmpty {
                            Text("The value for \(badValueNames.joined(separator: ", ")) contains a line break, which would press Enter. Remove the line break to continue.")
                                .foregroundStyle(.red)
                        } else if !blankValueNames.isEmpty {
                            Text("Still empty: \(blankValueNames.joined(separator: ", ")). To leave a value out on purpose, type a space.")
                                .accessibilityIdentifier("snippetFill.blankValues")
                        }
                    }
                }

                Section {
                    Text(verbatim: preview.isEmpty ? " " : snippetVisibleText(preview))
                        .font(TermexDesign.Typography.caption.monospaced())
                        .textSelection(.enabled)
                } header: {
                    Text("Text to send")
                } footer: {
                    Text(enterNote)
                }

                recipientSection
            }
            .plainPunctuationInCommandFields()
            .navigationTitle("\(actionLabel) Snippet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(actionLabel) {
                        guard let scope, canConfirm else { return }
                        onConfirm(preview, scope)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canConfirm)
                    .accessibilityIdentifier("snippetFill.confirm")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var recipientSection: some View {
        if recipients.isEmpty {
            Section("Send to") {
                Text("There is no session to send to.")
                    .foregroundStyle(.secondary)
            }
        } else if recipients.count == 1 {
            Section("Send to") {
                Text(recipients[0].label)
            }
        } else {
            Section {
                Picker("Send to", selection: $scope) {
                    if scope == nil {
                        Text("Choose a session").tag(SnippetDeliveryScope?.none)
                    }
                    ForEach(recipients) { recipient in
                        Text(recipient.label).tag(SnippetDeliveryScope?.some(.pane(recipient.id)))
                    }
                    Text("All connected sessions").tag(SnippetDeliveryScope?.some(.allConnected))
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("snippetFill.recipient")
            } header: {
                Text("Send to")
            } footer: {
                if scope == .allConnected {
                    Text("Every connected session will receive the text: \(recipients.map(\.label).joined(separator: ", ")). Sessions that are not connected, moved, closed or restarted when you confirm are skipped.")
                } else if scope == nil {
                    Text("No session has the keyboard focus. Choose where to send the text.")
                }
            }
        }
    }
}
