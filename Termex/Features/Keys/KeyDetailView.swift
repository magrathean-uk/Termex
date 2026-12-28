import os
import SSHCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// One saved key: change or forget its passphrase, or put its private key back on this device.
struct KeyDetailView: View {
    /// What the stored private key allows, read once per change and not on every render.
    private enum StoredKey {
        case missing
        case secureEnclave
        case encrypted
        case unencrypted
    }

    @Environment(\.modelContext) private var modelContext
    let key: KeyRecord

    @State private var storedKey: StoredKey = .unencrypted
    @State private var savedPassphraseMissing = false
    @State private var passphrase = ""
    @State private var confirmsForgetting = false
    @State private var notice: String?
    @State private var errorMessage: String?

    var body: some View {
        // Another device can delete the key while this screen is open.
        if key.isDeleted || key.modelContext == nil {
            ContentUnavailableView("Key Deleted", systemImage: "key")
        } else {
            details
        }
    }

    private var details: some View {
        List {
            Section {
                KeyIdentityRow(
                    name: key.displayName,
                    keyType: key.keyType,
                    fingerprint: key.fingerprint,
                    statusLines: storedKey == .secureEnclave ? ["Stored in the Secure Enclave of this device"] : [passphraseStatus],
                    warningLines: storedKey == .missing ? ["Private key is missing on this device."] : []
                )
            }

            if storedKey == .encrypted {
                Section {
                    SecureField("Passphrase", text: $passphrase)
                        .textContentType(.oneTimeCode)
                        .autocorrectionDisabled()
                        .onSubmit { savePassphrase() }
                    Button(key.passphraseKeychainID == nil ? "Save Passphrase" : "Change Saved Passphrase") {
                        savePassphrase()
                    }
                    .disabled(passphrase.isEmpty)
                    .accessibilityIdentifier("keyDetail.savePassphrase")
                } header: {
                    Text("Passphrase")
                } footer: {
                    Text("Termex tries the passphrase on the key and then saves it on this device. The key itself does not change.")
                }
            }

            if let notice {
                Text(notice)
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
            }

            if storedKey != .secureEnclave {
                Section {
                    if key.passphraseKeychainID != nil {
                        Button("Forget Passphrase", role: .destructive) { confirmsForgetting = true }
                            .accessibilityIdentifier("keyDetail.forgetPassphrase")
                    }
                    NavigationLink("Re-import Key") { KeyReimportView(key: key) }
                        .accessibilityIdentifier("keyDetail.reimport")
                } footer: {
                    Text("Re-import puts the private key back under this entry, so servers that use it keep working.")
                }
            }
        }
        .navigationTitle("Key")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .confirmationDialog(
            "Forget the passphrase?",
            isPresented: $confirmsForgetting,
            titleVisibility: .visible
        ) {
            Button("Forget Passphrase", role: .destructive) { forgetPassphrase() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(forgetMessage)
        }
    }

    private var passphraseStatus: String {
        KeyIdentityPresentation.passphraseStatus(
            encrypted: storedKey == .missing ? nil : storedKey == .encrypted,
            passphraseSaved: key.passphraseKeychainID != nil,
            savedPassphraseMissing: savedPassphraseMissing
        )
    }

    private var forgetMessage: String {
        let message = "Termex asks for the passphrase the next time it needs the key. The key itself stays."
        return TermexModelContainerFactory.launchSyncMode == .appleCloud
            ? message + " Your other devices that sync through iCloud will ask for it too."
            : message
    }

    private func reload() {
        guard key.modelContext != nil else { return }
        if let id = key.passphraseKeychainID {
            savedPassphraseMissing = LocalSecureStore.presenceStatus(id: id) == .missing
        } else {
            savedPassphraseMissing = false
        }
        guard let data = LocalSecureStore.read(id: key.keychainID) else {
            storedKey = .missing
            return
        }
        if SecureEnclaveKeyStore.isStoredReference(data) {
            storedKey = .secureEnclave
        } else {
            storedKey = (try? OpenSSHPrivateKeyParser.isEncrypted(data)) == true ? .encrypted : .unencrypted
        }
    }

    private func savePassphrase() {
        guard !passphrase.isEmpty else { return }
        notice = nil
        errorMessage = nil
        do {
            try CredentialRepair.savePassphrase(passphrase, for: key)
            passphrase = ""
            notice = "Passphrase saved."
        } catch {
            errorMessage = KeyRepairMessage.text(for: error)
        }
        reload()
    }

    private func forgetPassphrase() {
        notice = nil
        errorMessage = nil
        do {
            try CredentialRepair.clearPassphrase(for: key, in: modelContext)
            notice = "Passphrase forgotten."
        } catch {
            Log.general.error("Failed to forget a passphrase: \(error.localizedDescription, privacy: .private)")
            errorMessage = "The passphrase could not be removed. \(error.localizedDescription)"
        }
        reload()
    }
}

struct KeyReimportView: View {
    @Environment(\.dismiss) private var dismiss
    let key: KeyRecord

    @State private var viewModel = KeyImportViewModel()
    @State private var showingFileImporter = false

    var body: some View {
        @Bindable var viewModel = viewModel
        Form {
            Section {
                TextEditor(text: $viewModel.keyText)
                    .frame(minHeight: 140)
                    .font(TermexDesign.Typography.metadata.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: viewModel.keyText) { _, _ in
                        viewModel.checkEncryption()
                    }
                Button("Import From File") {
                    showingFileImporter = true
                }
            } header: {
                Text("Private Key")
            } footer: {
                Text("Only the same key is accepted. Termex compares its fingerprint with the saved one.")
            }

            if viewModel.isEncrypted {
                Section("Passphrase") {
                    SecureField("Passphrase", text: $viewModel.passphrase)
                        .textContentType(.oneTimeCode)
                        .autocorrectionDisabled()
                    // A passphrase that is already saved is always replaced: it may not fit this file.
                    if key.modelContext != nil, key.passphraseKeychainID == nil {
                        Toggle("Save passphrase", isOn: $viewModel.savePassphrase)
                    }
                }
            }

            if let error = viewModel.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle("Re-import Key")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(
                        viewModel.isFilePending
                            || viewModel.keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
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
        .onDisappear { viewModel.discardPendingFile() }
    }

    private func save() {
        guard !viewModel.isFilePending else { return }
        viewModel.errorMessage = nil
        guard key.modelContext != nil else {
            viewModel.errorMessage = "This key was deleted. Import the file as a new key instead."
            return
        }
        do {
            try CredentialRepair.reimportPrivateKey(
                Data(viewModel.keyText.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
                for: key,
                passphrase: viewModel.passphrase,
                savesPassphrase: viewModel.savePassphrase
            )
            dismiss()
        } catch {
            viewModel.errorMessage = KeyRepairMessage.text(for: error)
        }
    }
}

enum KeyRepairMessage {
    static func text(for error: Error) -> String {
        (error as? KeyRepairError)?.errorDescription ?? UserFacingMessage.keyImport(error)
    }
}
