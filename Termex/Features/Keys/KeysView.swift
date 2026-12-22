@preconcurrency import NIOSSH
import os
import SSHCore
import SwiftData
import SwiftUI
import UIKit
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
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        Log.keyImport.debug(" security scoped access = \(hasAccess)")

        let text: String
        do {
            let data = try Data(contentsOf: url)
            Log.keyImport.debug(" read \(data.count) bytes")

            guard let decoded = String(data: data, encoding: .utf8) else {
                errorMessage = "Key file must be UTF-8 text."
                Log.keyImport.debug(" ERROR - not UTF-8")
                return
            }
            text = decoded
        } catch {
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
        nativeCoreAvailability: NativeCoreAvailability = .current,
        secureStore: SecureStoreAdapter = .live,
        modelContext: ModelContext
    ) throws -> KeyRecord {
        let trimmed = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "Termex.KeyImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Key text is required.",
            ])
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyData = Data(trimmed.utf8)
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData)
        let securityKeyMessage = SecurityKeyImportPolicy.rejectionMessage(
            keyType: publicInfo.type,
            availability: nativeCoreAvailability
        )
        if let securityKeyMessage {
            throw NSError(domain: "Termex.KeyImport", code: 2, userInfo: [
                NSLocalizedDescriptionKey: securityKeyMessage,
            ])
        }
        let isEncrypted = (try? OpenSSHPrivateKeyParser.isEncrypted(keyData)) ?? false
        let isSecurityKey = SecurityKeySSHSupport.detectKeyType(publicInfo.type) != .notSecurityKey

        var passphraseToSave: Data?
        if isEncrypted {
            if !passphrase.isEmpty {
                if isSecurityKey {
                    _ = try OpenSSHPrivateKeyParser.securityKeyInfo(keyData, passphrase: passphrase)
                } else {
                    _ = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: passphrase)
                }
                if savePassphrase {
                    passphraseToSave = Data(passphrase.utf8)
                }
            }
        } else if isSecurityKey {
            _ = try OpenSSHPrivateKeyParser.securityKeyInfo(keyData, passphrase: nil)
        } else {
            _ = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: nil)
        }

        let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicInfo.data)
        let certificates = try modelContext.fetch(FetchDescriptor<CertificateRecord>())

        // Key records sync and survive a move to a new device, their secrets do not.
        // Servers name the record they were given, so its secret goes back under it.
        let incomplete = try modelContext.fetch(FetchDescriptor<KeyRecord>()).filter { record in
            guard record.comparableFingerprint == fingerprint else { return false }
            if secureStore.presenceStatus(record.keychainID) == .missing { return true }
            guard passphraseToSave != nil, let passphraseID = record.passphraseKeychainID else { return false }
            return secureStore.presenceStatus(passphraseID) == .missing
        }
        if let restored = incomplete.first {
            for record in incomplete {
                try secureStore.saveSensitive(record.keychainID, keyData)
                if let passphraseToSave {
                    let passphraseID = record.passphraseKeychainID ?? UUID().uuidString
                    try secureStore.saveSensitive(passphraseID, passphraseToSave)
                    record.passphraseKeychainID = passphraseID
                }
                record.publicKeyData = publicInfo.data
            }
            CertificateLinks.attach(certificates, to: incomplete)
            try modelContext.save()
            return restored
        }

        var passphraseKeychainID: String?
        if let passphraseToSave {
            let passphraseID = UUID().uuidString
            try secureStore.saveSensitive(passphraseID, passphraseToSave)
            passphraseKeychainID = passphraseID
        }
        let keychainID = UUID().uuidString
        try secureStore.saveSensitive(keychainID, keyData)

        let record = KeyRecord(
            name: trimmedName,
            keyType: publicInfo.type,
            keychainID: keychainID,
            passphraseKeychainID: passphraseKeychainID,
            publicKeyData: publicInfo.data,
            fingerprint: fingerprint,
            comment: nil
        )
        CertificateLinks.attach(certificates, to: [record])
        modelContext.insert(record)
        try modelContext.save()
        return record
    }
}

struct KeysView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    private var unlockCache = KeyUnlockCache.shared
    @State private var pendingDeletion: PendingDeletion?
    @State private var deletionError: String?

    /// Holds the dialog's text, so the dialog never reads a record that is already deleted.
    private struct PendingDeletion {
        let key: KeyRecord
        let title: String
        let message: String
    }

    var body: some View {
        List {
            if keys.isEmpty {
                ContentUnavailableView {
                    Label("No Keys", systemImage: "key")
                } description: {
                    Text("Generate a new SSH key or import an existing one to authenticate with your servers.")
                } actions: {
                    NavigationLink {
                        KeyGenerationView()
                    } label: {
                        Label("Generate Key", systemImage: "wand.and.sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("keys.generateFromEmpty")
                    NavigationLink {
                        KeyImportView()
                    } label: {
                        Label("Import Key", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("keys.importFromEmpty")
                }
            } else {
                ForEach(keys) { key in
                    let state = encryptionState(for: key)
                    let issue = localSecretIssue(for: key)
                    let passphraseMissing = issue == .missingPassphrase || issue == .missingKeyAndPassphrase
                    let encrypted: Bool? = {
                        switch state {
                        case .encrypted: return true
                        case .unlocked: return false
                        case .unknown: return nil
                        }
                    }()
                    KeyIdentityRow(
                        name: key.displayName,
                        keyType: key.keyType,
                        fingerprint: key.fingerprint,
                        statusLines: [
                            KeyIdentityPresentation.passphraseStatus(
                                encrypted: encrypted,
                                passphraseSaved: key.passphraseKeychainID != nil,
                                savedPassphraseMissing: passphraseMissing
                            )
                        ] + [KeyIdentityPresentation.certificateSummary(count: key.certificateIDs.count)].compactMap { $0 },
                        warningLines: issue.map { [$0.detail] } ?? []
                    )
                    .contextMenu {
                        if let line = KeyIdentityPresentation.publicKeyLine(for: key) {
                            Button("Copy Public Key", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = line
                            }
                            ShareLink(item: line) {
                                Label("Share Public Key", systemImage: "square.and.arrow.up")
                            }
                        }
                        if let fingerprint = KeyIdentityPresentation.fullFingerprint(key.fingerprint) {
                            Button("Copy Fingerprint", systemImage: "number") {
                                UIPasteboard.general.string = fingerprint
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            confirmDeletion(of: key)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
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
        .confirmationDialog(
            pendingDeletion?.title ?? "Delete key?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { pending in
            Button("Delete Key", role: .destructive) {
                pendingDeletion = nil
                delete(pending.key)
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { pending in
            Text(pending.message)
        }
        .alert("Could Not Delete Key", isPresented: Binding(
            get: { deletionError != nil },
            set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) { deletionError = nil }
        } message: {
            Text(deletionError ?? "Please try again.")
        }
    }

    private func confirmDeletion(of key: KeyRecord) {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            pendingDeletion = PendingDeletion(
                key: key,
                title: "Delete \(key.displayName)?",
                message: KeyIdentityPresentation.keyDeletionMessage(
                    servers: KeyIdentityPresentation.serverNames(using: key, in: servers),
                    keepsCopy: keys.contains {
                        $0.keychainID == key.keychainID && $0.persistentModelID != key.persistentModelID
                    },
                    location: location(of: key),
                    syncMode: TermexModelContainerFactory.launchSyncMode
                )
            )
        } catch {
            deletionError = error.localizedDescription
        }
    }

    private func location(of key: KeyRecord) -> KeyIdentityPresentation.KeyLocation {
        if LocalSecureStore.presenceStatus(id: key.keychainID) == .missing { return .missingOnThisDevice }
        guard let data = LocalSecureStore.read(id: key.keychainID) else { return .stored }
        return SecureEnclaveKeyStore.isStoredReference(data) ? .secureEnclave : .stored
    }

    private func delete(_ key: KeyRecord) {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            try CredentialRepair.deleteKeys(
                [key],
                servers: servers,
                in: modelContext,
                unlockCache: unlockCache
            )
        } catch {
            Log.general.error("Failed to delete key: \(error.localizedDescription, privacy: .private)")
            deletionError = error.localizedDescription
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
        let inventory = SecretInventory.forKey(key)
        let isKeyMissing = !inventory.missingEntries(kind: .privateKey).isEmpty
        let isPassphraseMissing = !inventory.missingEntries(kind: .keyPassphrase).isEmpty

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
                    .font(TermexDesign.Typography.metadata.monospaced())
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
                        .textContentType(.oneTimeCode)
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
            if case let .success(urls) = result, let url = urls.first {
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
