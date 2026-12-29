import SwiftData
import SwiftUI
import UIKit

/// Creates a key without leaving a server form, then shows what has to be added to the server.
struct GenerateKeyRows: View {
    let accessibilityIdentifier: String
    let onGenerated: (KeyRecord) -> Void

    @State private var isGenerating = false
    @State private var generated = GeneratedKeyHandover()
    @State private var publicKey: String?

    var body: some View {
        Button("Generate Key") {
            generated = GeneratedKeyHandover()
            isGenerating = true
        }
        .accessibilityIdentifier(accessibilityIdentifier)
        .sheet(isPresented: $isGenerating, onDismiss: useGeneratedKey) {
            NavigationStack {
                KeyGenerationView { generated.keep($0) }
            }
        }

        if let publicKey {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add this public key to ~/.ssh/authorized_keys on the server, as one line.")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: publicKey)
                    .font(TermexDesign.Typography.caption.monospaced())
                    .textSelection(.enabled)
            }
            Button("Copy Public Key", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = publicKey
            }
        }
    }

    private func useGeneratedKey() {
        guard let key = generated.take() else { return }
        publicKey = KeyIdentityPresentation.publicKeyLine(for: key)
        onGenerated(key)
    }
}

/// Carries the key that one Generate Key sheet has saved to the form behind it. Without a saved key, as after
/// Cancel or a failed save, there is nothing to select, whatever else was added to the library meanwhile.
struct GeneratedKeyHandover {
    private var key: KeyRecord?

    mutating func keep(_ savedKey: KeyRecord) {
        key = savedKey
    }

    /// The saved key, once. A key that was deleted before the sheet closed is left out.
    mutating func take() -> KeyRecord? {
        defer { key = nil }
        guard let key, !key.isDeleted, key.modelContext != nil else { return nil }
        return key
    }
}
