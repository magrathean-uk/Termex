import Crypto
import SSHCore
import SwiftData
import SwiftUI

struct KeyGenerationView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var generatedPublicKey: String?
    @State private var errorMessage: String?
    @State private var isSaved = false

    var body: some View {
        Form {
            Section("Key Details") {
                TextField("Name (optional)", text: $name)
                    .autocorrectionDisabled()
                    .textContentType(.none)
            }

            Section {
                Text("Type: Ed25519")
                    .foregroundStyle(.secondary)
                Text("A new Ed25519 keypair will be generated and the private key stored securely on this device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let pubKey = generatedPublicKey {
                Section("Public Key") {
                    Text(pubKey)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = pubKey
                    } label: {
                        Label("Copy Public Key", systemImage: "doc.on.doc")
                    }
                }
            }

            if let error = errorMessage {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle("Generate Key")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaved {
                    Button("Done") { dismiss() }
                } else {
                    Button("Generate") { generate() }
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                if !isSaved {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func generate() {
        errorMessage = nil
        let comment = name.trimmingCharacters(in: .whitespacesAndNewlines)

        let (privateKeyData, publicKeyLine) = KeyGenerator.generateEd25519(name: comment)

        do {
            // Parse to get fingerprint + validate
            let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(privateKeyData)
            let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicInfo.data)

            let keychainID = UUID().uuidString
            try LocalSecureStore.saveSensitive(id: keychainID, data: privateKeyData)

            let record = KeyRecord(
                name: comment,
                keyType: publicInfo.type,
                keychainID: keychainID,
                publicKeyData: publicInfo.data,
                fingerprint: fingerprint,
                comment: comment.isEmpty ? nil : comment
            )
            modelContext.insert(record)
            try modelContext.save()

            generatedPublicKey = publicKeyLine
            isSaved = true
        } catch {
            errorMessage = "Failed to generate key: \(error.localizedDescription)"
        }
    }
}
