import SwiftData
import SwiftUI
import UIKit

/// Creates a key without leaving a server form, then shows what has to be added to the server.
struct GenerateKeyRows: View {
    let accessibilityIdentifier: String
    let onGenerated: (KeyRecord) -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var isGenerating = false
    @State private var keyIDsBefore: Set<String> = []
    @State private var publicKey: String?

    var body: some View {
        Button("Generate Key") {
            keyIDsBefore = Set(storedKeys().map(\.keychainID))
            isGenerating = true
        }
        .accessibilityIdentifier(accessibilityIdentifier)
        .sheet(isPresented: $isGenerating, onDismiss: useGeneratedKey) {
            NavigationStack {
                KeyGenerationView()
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

    private func storedKeys() -> [KeyRecord] {
        (try? modelContext.fetch(FetchDescriptor<KeyRecord>())) ?? []
    }

    private func useGeneratedKey() {
        // A record that arrived by sync in the meantime has no private key on this device.
        guard let key = storedKeys().first(where: {
            !keyIDsBefore.contains($0.keychainID)
                && SecureStoreAdapter.live.presenceStatus($0.keychainID) == .present
        }) else { return }
        publicKey = KeyIdentityPresentation.publicKeyLine(for: key)
        onGenerated(key)
    }
}
