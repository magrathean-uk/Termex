import SwiftUI

/// Presents the result of an on-device assistant call: a spinner while running,
/// the generated text when done, an error if it fails, and a copy action.
struct AssistantResultSheet: View {
    let title: String
    let produce: () async throws -> String

    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .loading
    @State private var copied = false

    private enum Phase {
        case loading
        case result(String)
        case failure(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch phase {
                    case .loading:
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Thinking on-device")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)

                    case .result(let text):
                        Label("Generated on this device. It is an explanation, not the recorded connection result.", systemImage: "sparkles")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            UIPasteboard.general.string = text
                            copied = true
                        } label: {
                            Label(copied ? "Copied!" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                    case .failure(let message):
                        Label("Couldn't generate a response", systemImage: "exclamationmark.triangle")
                            .font(TermexDesign.Typography.rowTitle)
                        Text(message)
                            .foregroundStyle(.secondary)
                    }

                    Text("Generated on your device. Nothing is sent to a server.")
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            do {
                let text = try await produce()
                phase = .result(text)
            } catch {
                phase = .failure(error.localizedDescription)
            }
        }
    }
}
