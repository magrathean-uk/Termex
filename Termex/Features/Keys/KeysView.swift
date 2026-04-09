import os
@preconcurrency import NIOSSH
import SSHCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class KeyImportViewModel {
    var name: String = ""
    var keyText: String = ""
    var passphrase: String = ""
    var savePassphrase: Bool = false
    var isEncrypted: Bool = false
    var errorMessage: String?

    func checkEncryption() {
        let trimmed = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isEncrypted = false
            return
        }
        let keyData = Data(trimmed.utf8)
        isEncrypted = (try? OpenSSHPrivateKeyParser.isEncrypted(keyData)) ?? false
    }

    func loadFile(url: URL) {
        Log.keyImport.debug(" loadFile called for \(url.lastPathComponent)")
        // Need security-scoped access for sandboxed apps
        let hasAccess = url.startAccessingSecurityScopedResource()
        Log.keyImport.debug(" security scoped access = \(hasAccess)")

        let text: String
        do {
            let data = try Data(contentsOf: url)
            Log.keyImport.debug(" read \(data.count) bytes")
            if hasAccess { url.stopAccessingSecurityScopedResource() }

            guard let decoded = String(data: data, encoding: .utf8) else {
                errorMessage = "Key file must be UTF-8 text."
                Log.keyImport.debug(" ERROR - not UTF-8")
                return
            }
            text = decoded
        } catch {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
            Log.keyImport.debug(" ERROR - \(error.localizedDescription)")
            errorMessage = UserFacingMessage.keyImport(error)
            return
        }

        let fileName = url.deletingPathExtension().lastPathComponent
        Log.keyImport.debug(" scheduling property update for text length=\(text.count)")

        // Delay updates to avoid SwiftUI dismissing the nested import sheet after file selection.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            Log.keyImport.debug(" executing delayed property update")
            self?.keyText = text
            if self?.name.isEmpty == true {
                self?.name = fileName
            }
            self?.checkEncryption()
            self?.errorMessage = nil
            Log.keyImport.debug(
                "SUCCESS - loaded key, name=\(self?.name ?? ""), text length=\(text.count), encrypted=\(self?.isEncrypted ?? false)"
            )
        }
    }
}

enum KeyImportService {
    static func importKey(
        name: String,
        keyText: String,
        passphrase: String = "",
        savePassphrase: Bool = false,
        modelContext: ModelContext
    ) throws -> KeyRecord {
        let trimmed = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "Termex.KeyImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Key text is required."
            ])
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let keychainID = UUID().uuidString
        let keyData = Data(trimmed.utf8)
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData)
        let isEncrypted = (try? OpenSSHPrivateKeyParser.isEncrypted(keyData)) ?? false

        var passphraseKeychainID: String?
        if isEncrypted {
            if !passphrase.isEmpty {
                _ = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: passphrase)
                if savePassphrase {
                    let ppID = UUID().uuidString
                    try LocalSecureStore.saveSensitive(id: ppID, data: Data(passphrase.utf8))
                    passphraseKeychainID = ppID
                }
            }
        } else {
            _ = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: nil)
        }

        let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicInfo.data)
        try LocalSecureStore.saveSensitive(id: keychainID, data: keyData)

        let record = KeyRecord(
            name: trimmedName,
            keyType: publicInfo.type,
            keychainID: keychainID,
            passphraseKeychainID: passphraseKeychainID,
            publicKeyData: publicInfo.data,
            fingerprint: fingerprint,
            comment: nil
        )
        modelContext.insert(record)
        try modelContext.save()
        return record
    }
}

struct KeysView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    private var unlockCache = KeyUnlockCache.shared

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
                        let isUnlocked =
                            state == .unlocked || unlockCache.isMarkedUnlocked(key.keychainID)
                        let isEncrypted = state == .encrypted
                        let localSecretIssue = localSecretIssue(for: key)
                        if isUnlocked || isEncrypted || !key.certificateIDs.isEmpty || localSecretIssue != nil {
                            HStack(spacing: 6) {
                                if let localSecretIssue {
                                    StatusBadge(text: localSecretIssue.badgeText, color: .orange)
                                }
                                if isEncrypted {
                                    StatusBadge(text: "Encrypted", color: .orange)
                                }
                                if isUnlocked {
                                    StatusBadge(text: "Unlocked", color: .green)
                                }
                                if !key.certificateIDs.isEmpty {
                                    StatusBadge(text: "Cert-attached", color: .blue)
                                }
                                if key.passphraseKeychainID != nil {
                                    StatusBadge(text: "PP saved", color: .purple)
                                }
                            }
                        }
                        if !key.certificateIDs.isEmpty {
                            Text("Certificates: \(key.certificateIDs.count)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let localSecretIssue {
                            Text(localSecretIssue.detail)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .onDelete(perform: delete)
            }
        }
        .navigationTitle("Keys")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    NavigationLink {
                        KeyGenerationView()
                    } label: {
                        Label("Generate Key", systemImage: "wand.and.sparkles")
                    }
                    NavigationLink {
                        KeyImportView()
                    } label: {
                        Label("Import Key", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
    }

    private func delete(at offsets: IndexSet) {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            for index in offsets {
                let key = keys[index]
                for server in servers {
                    _ = server.removeStaleKeyID(key.keychainID)
                }
                LocalSecureStore.delete(id: key.keychainID)
                if let passphraseID = key.passphraseKeychainID {
                    LocalSecureStore.delete(id: passphraseID)
                }
                unlockCache.clear(id: key.keychainID)
                modelContext.delete(key)
            }
            try modelContext.save()
        } catch {
            Log.general.error("Failed to delete key: \(error.localizedDescription, privacy: .private)")
        }
    }

    private enum EncryptionState {
        case unlocked
        case encrypted
        case unknown
    }

    private enum LocalSecretIssue {
        case missingKey
        case missingPassphrase
        case missingKeyAndPassphrase

        var badgeText: String {
            switch self {
            case .missingKey:
                return "Key Missing"
            case .missingPassphrase:
                return "PP Missing"
            case .missingKeyAndPassphrase:
                return "Needs Re-import"
            }
        }

        var detail: String {
            switch self {
            case .missingKey:
                return "Private key is missing on this device."
            case .missingPassphrase:
                return "Saved passphrase is missing on this device."
            case .missingKeyAndPassphrase:
                return "Private key and saved passphrase are missing on this device."
            }
        }
    }

    private func encryptionState(for key: KeyRecord) -> EncryptionState {
        guard let keyData = LocalSecureStore.read(id: key.keychainID) else {
            return .unknown
        }
        if (try? OpenSSHPrivateKeyParser.isEncrypted(keyData)) == true {
            return .encrypted
        }
        do {
            _ = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: nil)
            return .unlocked
        } catch {
            return .unknown
        }
    }

    private func localSecretIssue(for key: KeyRecord) -> LocalSecretIssue? {
        let isKeyMissing = LocalSecureStore.presenceStatus(id: key.keychainID) == .missing
        let isPassphraseMissing = key.passphraseKeychainID.map {
            LocalSecureStore.presenceStatus(id: $0) == .missing
        } ?? false

        switch (isKeyMissing, isPassphraseMissing) {
        case (true, true):
            return .missingKeyAndPassphrase
        case (true, false):
            return .missingKey
        case (false, true):
            return .missingPassphrase
        case (false, false):
            return nil
        }
    }
}

struct KeyImportView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var viewModel = KeyImportViewModel()
    @State private var showingFileImporter = false
    private let onImported: ((KeyRecord) -> Void)?

    init(onImported: ((KeyRecord) -> Void)? = nil) {
        self.onImported = onImported
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        Form {
            Section("Key") {
                TextField("Name", text: $viewModel.name)
                    .textContentType(.none)
                    .autocorrectionDisabled()
                TextEditor(text: $viewModel.keyText)
                    .frame(minHeight: 140)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    .onChange(of: viewModel.keyText) { _, _ in
                        viewModel.checkEncryption()
                    }
                Button("Import From File") {
                    showingFileImporter = true
                }
            }

            if self.viewModel.isEncrypted {
                Section("Passphrase") {
                    SecureField("Passphrase", text: $viewModel.passphrase)
                        .textContentType(.none)
                        .autocorrectionDisabled()
                    Toggle("Save passphrase", isOn: $viewModel.savePassphrase)
                }
            }

            if let error = viewModel.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle("Import Key")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
            }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.data, .plainText],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.loadFile(url: url)
            }
        }
    }

    private func save() {
        Log.keyImport.debug(" save() called")
        viewModel.errorMessage = nil
        let trimmed = viewModel.keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = viewModel.name.trimmingCharacters(in: .whitespacesAndNewlines)
        Log.keyImport.debug(" saving key with name=\(name), text length=\(trimmed.count)")

        do {
            let record = try KeyImportService.importKey(
                name: name,
                keyText: trimmed,
                passphrase: viewModel.passphrase,
                savePassphrase: viewModel.savePassphrase,
                modelContext: modelContext
            )
            Log.keyImport.debug(" SUCCESS - key saved to database")
            onImported?(record)
            dismiss()
        } catch {
            Log.keyImport.debug(" ERROR - \(error)")
            viewModel.errorMessage = UserFacingMessage.keyImport(error)
        }
    }
}
