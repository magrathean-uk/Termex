import Foundation
import SwiftUI
import SwiftData

struct KeysView: View {
    @Query private var servers: [ServerRecord]
    @AppStorage(SettingsDefaults.globalKeyIDKey) private var globalKeyID = ""

    @State private var savedKeys: [StoredKey] = []
    @State private var showingNewKeySheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Keys")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    NavigationLink {
                        GlobalKeyPickerView(keys: availableKeys, selectedKeyID: $globalKeyID)
                    } label: {
                        SettingsRowLabel(
                            icon: "key",
                            title: "Global Key",
                            subtitle: "Fallback when no per-server key exists",
                            trailingText: selectedKeyName,
                            showsChevron: true
                        )
                        .padding(.vertical, DesignTokens.spacing[1])
                    }
                    .buttonStyle(.plain)
                }
            }

            PrimaryActionCard(action: {
                showingNewKeySheet = true
            }) {
                HStack(spacing: DesignTokens.spacing[2]) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ColorTokens.accent)
                    Text("New Key")
                        .font(.bodySemibold)
                        .foregroundStyle(ColorTokens.textPrimary)
                    Spacer()
                }
            }
        }
        .sheet(isPresented: $showingNewKeySheet) {
            NewKeySheet { newKey in
                KeyStore.add(newKey)
                savedKeys = KeyStore.load()
                globalKeyID = newKey.id
            }
        }
        .task {
            savedKeys = KeyStore.load()
        }
    }

    private var availableKeys: [StoredKey] {
        var map: [String: StoredKey] = [:]
        for key in savedKeys {
            map[key.id] = key
        }
        for server in servers {
            guard let keyID = server.publicKeyKeychainID else { continue }
            let displayName = server.publicKeyName?.isEmpty == false ? server.publicKeyName ?? "" : serverDisplayName(server)
            let key = StoredKey(id: keyID, name: displayName, createdAt: server.createdAt)
            if map[keyID] == nil {
                map[keyID] = key
            }
        }
        return map.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedKeyName: String {
        guard !globalKeyID.isEmpty else { return "None" }
        return availableKeys.first(where: { $0.id == globalKeyID })?.name ?? "Unknown"
    }

    private func serverDisplayName(_ server: ServerRecord) -> String {
        let name = server.name.isEmpty ? server.hostname : server.name
        return "Key from \(name)"
    }
}

struct GlobalKeyPickerView: View {
    let keys: [StoredKey]
    @Binding var selectedKeyID: String

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
                        SectionHeader(title: "Global Key")
                        InsetGroupedSection {
                            VStack(spacing: 0) {
                                Button {
                                    selectedKeyID = ""
                                } label: {
                                    HStack(spacing: DesignTokens.spacing[2]) {
                                        Text("None")
                                            .font(.bodySemibold)
                                            .foregroundStyle(ColorTokens.textPrimary)
                                        Spacer()
                                        if selectedKeyID.isEmpty {
                                            Image(systemName: "checkmark")
                                                .font(.captionSemibold)
                                                .foregroundStyle(ColorTokens.accent)
                                        }
                                    }
                                    .padding(.vertical, DesignTokens.spacing[1])
                                }
                                .buttonStyle(.plain)

                                if !keys.isEmpty {
                                    SettingsRowDivider()
                                }

                                if keys.isEmpty {
                                    Text("No keys available yet.")
                                        .font(.footnote)
                                        .foregroundStyle(ColorTokens.textSecondary)
                                        .padding(.vertical, DesignTokens.spacing[1])
                                } else {
                                    ForEach(Array(keys.enumerated()), id: \.element.id) { index, key in
                                        Button {
                                            selectedKeyID = key.id
                                        } label: {
                                            HStack(spacing: DesignTokens.spacing[2]) {
                                                Text(key.name)
                                                    .font(.bodySemibold)
                                                    .foregroundStyle(ColorTokens.textPrimary)
                                                Spacer()
                                                if key.id == selectedKeyID {
                                                    Image(systemName: "checkmark")
                                                        .font(.captionSemibold)
                                                        .foregroundStyle(ColorTokens.accent)
                                                }
                                            }
                                            .padding(.vertical, DesignTokens.spacing[1])
                                        }
                                        .buttonStyle(.plain)

                                        if index < keys.count - 1 {
                                            SettingsRowDivider()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.top, DesignTokens.spacing[4])
                .padding(.bottom, DesignTokens.spacing[5])
            }
        }
        .navigationTitle("Global Key")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SecureEnclaveKeysView: View {
    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
                        SectionHeader(title: "Secure Enclave")
                        SurfaceCard {
                            VStack(alignment: .leading, spacing: DesignTokens.spacing[1]) {
                                Text("No secure enclave keys yet.")
                                    .font(.bodySemibold)
                                    .foregroundStyle(ColorTokens.textPrimary)
                                Text("Create hardware-backed keys for stronger security.")
                                    .font(.footnote)
                                    .foregroundStyle(ColorTokens.textSecondary)
                            }
                        }
                    }

                    PrimaryActionCard(action: {}) {
                        HStack(spacing: DesignTokens.spacing[2]) {
                            Image(systemName: "lock.fill")
                                .font(.title3)
                                .foregroundStyle(ColorTokens.accent)
                            Text("Create Secure Key")
                                .font(.bodySemibold)
                                .foregroundStyle(ColorTokens.textPrimary)
                            Spacer()
                        }
                    }
                    .opacity(0.6)
                    .disabled(true)
                }
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.top, DesignTokens.spacing[4])
                .padding(.bottom, DesignTokens.spacing[5])
            }
        }
        .navigationTitle("Secure Enclave")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct NewKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (StoredKey) -> Void

    @State private var keyName = ""
    @State private var keyData = ""
    @State private var passphrase = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                ColorTokens.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
                            SectionHeader(title: "Details")
                            InsetGroupedSection {
                                VStack(spacing: DesignTokens.spacing[1]) {
                                    TextField("Key name (optional)", text: $keyName)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled(true)
                                }
                                .padding(.vertical, DesignTokens.spacing[1])
                            }
                        }

                        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
                            SectionHeader(title: "Private Key")
                            InsetGroupedSection {
                                VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
                                    TextEditor(text: $keyData)
                                        .font(.system(.footnote, design: .monospaced))
                                        .frame(minHeight: 160)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled(true)
                                        .background(Color.clear)
                                        .hideScrollContentBackground()

                                    SecureField("Passphrase (if encrypted)", text: $passphrase)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled(true)

                                    Text("Supported PEM keys: ECDSA P-256/P-384/P-521 and Ed25519 (if supported). Encrypted keys require a passphrase.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, DesignTokens.spacing[3])
                    .padding(.top, DesignTokens.spacing[4])
                    .padding(.bottom, DesignTokens.spacing[5])
                }
            }
            .navigationTitle("New Key")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: keyData) { _, _ in
                errorMessage = nil
            }
            .onChange(of: passphrase) { _, _ in
                errorMessage = nil
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveKey()
                    }
                    .disabled(keyData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func saveKey() {
        let trimmed = keyData.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Key data is required."
            return
        }
        let trimmedPassphrase = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let passphraseValue = trimmedPassphrase.isEmpty ? nil : trimmedPassphrase
        guard let data = trimmed.data(using: .utf8) else {
            errorMessage = "Invalid key data encoding."
            return
        }

        do {
            _ = try parsePrivateKey(from: trimmed, passphrase: passphraseValue)
            let id = UUID().uuidString
            try KeychainHelper.save(id: id, data: data)
            let passphraseID = try passphraseValue.map { try storeSecret($0) }
            let name = keyName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = name.isEmpty ? "Imported Key" : name
            let newKey = StoredKey(id: id, name: displayName, createdAt: Date(), passphraseKeychainID: passphraseID)
            onSave(newKey)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func storeSecret(_ text: String) throws -> String {
        guard let data = text.data(using: .utf8) else {
            throw KeyInputError.invalidEncoding
        }
        let id = UUID().uuidString
        try KeychainHelper.save(id: id, data: data)
        return id
    }

    private enum KeyInputError: LocalizedError {
        case invalidEncoding

        var errorDescription: String? {
            switch self {
            case .invalidEncoding:
                return "Invalid text encoding."
            }
        }
    }
}
