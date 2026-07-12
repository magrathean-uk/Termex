import SwiftUI

/// Collects values for a snippet's `{{placeholders}}` before it is sent, then
/// returns the substituted command. Presented only when a snippet actually has
/// placeholders.
struct SnippetFillSheet: View {
    let command: String
    let onRun: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String]
    private let placeholders: [String]

    init(command: String, onRun: @escaping (String) -> Void) {
        self.command = command
        self.onRun = onRun
        let names = SnippetPlaceholders.names(in: command)
        self.placeholders = names
        _values = State(initialValue: Dictionary(uniqueKeysWithValues: names.map { ($0, "") }))
    }

    var body: some View {
        NavigationStack {
            Form {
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
                    Text(preview)
                        .font(TermexDesign.Typography.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Run Snippet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Run") {
                        onRun(SnippetPlaceholders.substitute(command, values: values))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var preview: String {
        SnippetPlaceholders.substitute(command, values: values)
    }
}
