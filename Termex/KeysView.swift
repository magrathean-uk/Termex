import SwiftUI
import SwiftData
import Combine
import UniformTypeIdentifiers
import Citadel
import SSHCore
@preconcurrency import NIOSSH

@MainActor
final class KeyImportViewModel: ObservableObject {
    @Published var name: String = ""
    @Published var keyText: String = ""
    @Published var errorMessage: String?

    func loadFile(url: URL) {
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                errorMessage = "Key file must be UTF-8 text."
                return
            }
            keyText = text
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func detectKeyType() -> String? {
        do {
            let detected = try SSHKeyDetection.detectPrivateKeyType(from: keyText)
            return detected.description
        } catch {
            return nil
        }
    }
}

struct KeysView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @State private var showingImporter = false
    @StateObject private var unlockCache = KeyUnlockCache.shared

    var body: some View {
        List {
            if keys.isEmpty {
                Text("No keys imported.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(keys) { key in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(key.displayName)
                            .font(.headline)
                        Text(key.keyType)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let fingerprint = key.fingerprint {
                            Text("SHA256:\(fingerprint)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        let state = encryptionState(for: key)
                        let isUnlocked = state == .unlocked || unlockCache.unlockedIDs.contains(key.keychainID)
                        let isEncrypted = state == .encrypted
                        if isUnlocked || isEncrypted || !key.certificateIDs.isEmpty {
                            HStack(spacing: 6) {
                                if isEncrypted {
                                    StatusBadge(text: "Encrypted", color: .orange)
                                }
                                if isUnlocked {
                                    StatusBadge(text: "Unlocked", color: .green)
                                }
                                if !key.certificateIDs.isEmpty {
                                    StatusBadge(text: "Cert-attached", color: .blue)
                                }
                            }
                        }
                        if !key.certificateIDs.isEmpty {
                            Text("Certificates: \(key.certificateIDs.count)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete(perform: delete)
            }
        }
        .navigationTitle("Keys")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingImporter = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingImporter) {
            KeyImportView()
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let key = keys[index]
            KeychainHelper.delete(id: key.keychainID)
            if let passphraseID = key.passphraseKeychainID {
                KeychainHelper.delete(id: passphraseID)
            }
            modelContext.delete(key)
        }
    }

    private enum EncryptionState {
        case unlocked
        case encrypted
        case unknown
    }

    private func encryptionState(for key: KeyRecord) -> EncryptionState {
        guard let keyData = KeychainHelper.read(id: key.keychainID) else {
            return .unknown
        }
        do {
            _ = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: nil)
            return .unlocked
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
            return .encrypted
        } catch {
            return .unknown
        }
    }
}

struct KeyImportView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @StateObject private var viewModel = KeyImportViewModel()
    @State private var showingFileImporter = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Key") {
                    TextField("Name", text: $viewModel.name)
                    TextEditor(text: $viewModel.keyText)
                        .frame(minHeight: 140)
                        .font(.system(.footnote, design: .monospaced))
                    Button("Import From File") {
                        showingFileImporter = true
                    }
                }

                if let error = viewModel.errorMessage {
                    Text(error)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Import Key")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.data, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        viewModel.loadFile(url: url)
                    }
                case .failure(let error):
                    viewModel.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func save() {
        viewModel.errorMessage = nil
        let trimmed = viewModel.keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            viewModel.errorMessage = "Key text is required."
            return
        }

        let name = viewModel.name.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let keychainID = UUID().uuidString
            let keyData = Data(trimmed.utf8)
            let privateKey = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: nil)
            let publicKeyData = OpenSSHPublicKeyParser.serializedPublicKeyData(from: privateKey.publicKey)
            let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicKeyData)
            let keyType = viewModel.detectKeyType() ?? "Unknown"

            try KeychainHelper.saveSensitive(id: keychainID, data: keyData)
            let record = KeyRecord(
                name: name,
                keyType: keyType,
                keychainID: keychainID,
                publicKeyData: publicKeyData,
                fingerprint: fingerprint,
                comment: nil
            )
            modelContext.insert(record)
            dismiss()
        } catch {
            viewModel.errorMessage = "Failed to import key. Encrypted keys are not supported yet."
        }
    }
}
