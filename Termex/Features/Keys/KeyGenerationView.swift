import Crypto
import SSHCore
import SwiftData
import SwiftUI

struct KeyGenerationView: View {
    private enum KeyStorageMode: String, CaseIterable, Identifiable {
        case ed25519
        case secureEnclaveP256

        var id: String { rawValue }

        var label: String {
            switch self {
            case .ed25519: return "Ed25519"
            case .secureEnclaveP256: return "Secure Enclave P-256"
            }
        }
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var keyStorageMode: KeyStorageMode = .ed25519
    @State private var requireUserPresence = false
    @State private var generatedPublicKey: String?
    @State private var errorMessage: String?
    @State private var isSaved = false
    private let onSaved: ((KeyRecord) -> Void)?

    /// `onSaved` gets the new key once, after it has been saved.
    init(onSaved: ((KeyRecord) -> Void)? = nil) {
        self.onSaved = onSaved
    }

    var body: some View {
        Form {
            Section("Key Details") {
                TextField("Name (optional)", text: $name)
                    .autocorrectionDisabled()
                    .textContentType(.none)
                Picker("Type", selection: $keyStorageMode) {
                    ForEach(KeyStorageMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                if keyStorageMode == .secureEnclaveP256 {
                    Toggle("Require Face ID or passcode", isOn: $requireUserPresence)
                }
            }
            .disabled(isSaved)

            Section {
                Text("Type: \(keyStorageMode.label)")
                    .foregroundStyle(.secondary)
                Text(helpText)
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            }

            if let pubKey = generatedPublicKey {
                Section("Public Key") {
                    Text(pubKey)
                        .font(TermexDesign.Typography.caption.monospaced())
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

    private var helpText: String {
        switch keyStorageMode {
        case .ed25519:
            return "A new Ed25519 keypair will be generated and the private key stored securely on this device."
        case .secureEnclaveP256:
            return requireUserPresence
                ? "A new P-256 keypair will be generated inside Secure Enclave; the private key is not exportable and every signature requires Face ID, Touch ID, or your passcode."
                : "A new P-256 keypair will be generated inside Secure Enclave; the private key is not exportable."
        }
    }

    private func generate() {
        errorMessage = nil
        let comment = name.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let generated = try generateKeyMaterial(comment: comment)

            let record = KeyRecord(
                name: comment,
                keyType: generated.keyType,
                keychainID: UUID().uuidString,
                publicKeyData: generated.publicKeyData,
                fingerprint: generated.fingerprint,
                comment: comment.isEmpty ? nil : comment
            )
            try KeyImportService.insert(record, privateKey: generated.privateKeyData, modelContext: modelContext)

            generatedPublicKey = generated.publicKeyLine
            isSaved = true
            onSaved?(record)
        } catch {
            errorMessage = "Failed to generate key: \(error.localizedDescription)"
        }
    }

    private func generateKeyMaterial(comment: String) throws -> (
        privateKeyData: Data,
        publicKeyLine: String,
        keyType: String,
        publicKeyData: Data,
        fingerprint: String
    ) {
        switch keyStorageMode {
        case .ed25519:
            let (privateKeyData, publicKeyLine) = KeyGenerator.generateEd25519(name: comment)
            let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(privateKeyData)
            let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicInfo.data)
            return (privateKeyData, publicKeyLine, publicInfo.type, publicInfo.data, fingerprint)
        case .secureEnclaveP256:
            let generated = try SecureEnclaveKeyStore.generate(
                comment: comment,
                requireUserPresence: requireUserPresence
            )
            return (
                generated.keyData,
                generated.publicKeyLine,
                "ecdsa-sha2-nistp256",
                generated.publicKeyData,
                generated.fingerprint
            )
        }
    }
}
