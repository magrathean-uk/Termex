import Foundation
import SwiftUI
import SwiftData

struct AgentForwardingSettingsView: View {
    @Query private var servers: [ServerRecord]
    @AppStorage(SettingsDefaults.agentForwardingKey) private var defaultAgentForwarding = SettingsDefaults.agentForwarding

    @State private var savedKeys: [StoredKey] = []
    @State private var selectedKeyIDs: Set<String> = []
    @State private var showingNewKeySheet = false

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    TopTitleHeader(
                        title: "Agent Forwarding",
                        subtitle: "Use local SSH keys on remote servers without copying them."
                    )

                    defaultsSection
                    forwardedKeysSection
                    setupSection
                }
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.top, DesignTokens.spacing[4])
                .padding(.bottom, DesignTokens.spacing[5])
            }
        }
        .navigationTitle("Agent Forwarding")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingNewKeySheet) {
            NewKeySheet { newKey in
                KeyStore.add(newKey)
                savedKeys = KeyStore.load()
                selectedKeyIDs.insert(newKey.id)
                persistSelection()
            }
        }
        .task {
            savedKeys = KeyStore.load()
            selectedKeyIDs = Set(SettingsDefaults.agentForwardingKeyIDs)
        }
        .onChange(of: selectedKeyIDs) { _, _ in
            persistSelection()
        }
    }

    private var defaultsSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Defaults")
            InsetGroupedSection {
                SettingsToggleRow(
                    icon: "key.horizontal",
                    title: "Enable by default",
                    subtitle: "New servers start with agent forwarding on",
                    isOn: $defaultAgentForwarding
                )
                .padding(.vertical, DesignTokens.spacing[1])
            }
        }
    }

    private var forwardedKeysSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Forwarded Keys")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    if availableKeys.isEmpty {
                        Text("No keys available yet.")
                            .font(.footnote)
                            .foregroundStyle(ColorTokens.textSecondary)
                            .padding(.vertical, DesignTokens.spacing[1])
                    } else {
                        ForEach(Array(availableKeys.enumerated()), id: \.element.id) { index, key in
                            Button {
                                toggleSelection(for: key)
                            } label: {
                                HStack(spacing: DesignTokens.spacing[2]) {
                                    Text(key.name)
                                        .font(.bodySemibold)
                                        .foregroundStyle(ColorTokens.textPrimary)
                                    Spacer()
                                    if selectedKeyIDs.contains(key.id) {
                                        Image(systemName: "checkmark")
                                            .font(.captionSemibold)
                                            .foregroundStyle(ColorTokens.accent)
                                    }
                                }
                                .padding(.vertical, DesignTokens.spacing[1])
                            }
                            .buttonStyle(.plain)

                            if index < availableKeys.count - 1 {
                                SettingsRowDivider()
                            }
                        }
                    }
                }
            }

            Text(forwardedKeysHint)
                .font(.footnote)
                .foregroundStyle(ColorTokens.textSecondary)

            PrimaryActionCard(action: {
                showingNewKeySheet = true
            }) {
                HStack(spacing: DesignTokens.spacing[2]) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ColorTokens.accent)
                    Text("Add Key")
                        .font(.bodySemibold)
                        .foregroundStyle(ColorTokens.textPrimary)
                    Spacer()
                }
            }
        }
    }

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Setup")
            InsetGroupedSection {
                setupRow(
                    icon: "1.circle",
                    title: "Add keys",
                    subtitle: "Import unencrypted ECDSA keys into Termex."
                )
                SettingsRowDivider()
                setupRow(
                    icon: "2.circle",
                    title: "Select forwarded keys",
                    subtitle: selectionSummary
                )
                SettingsRowDivider()
                setupRow(
                    icon: "3.circle",
                    title: "Enable per server",
                    subtitle: "Toggle Agent Forwarding in the server editor."
                )
            }

            Text("Reconnect to apply changes. Verify on the server with `ssh-add -l`.")
                .font(.footnote)
                .foregroundStyle(ColorTokens.textSecondary)
        }
    }

    private var selectionSummary: String {
        let count = selectedKeyCount
        if count == 0 {
            return "No keys selected yet."
        }
        return count == 1 ? "1 key selected." : "\(count) keys selected."
    }

    private var forwardedKeysHint: String {
        if selectedKeyCount == 0 {
            return "No keys selected. Termex uses the session key when key-based auth is used."
        }
        return "Only the selected keys are exposed to remote hosts."
    }

    private var selectedKeyCount: Int {
        availableKeys.filter { selectedKeyIDs.contains($0.id) }.count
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

    private func toggleSelection(for key: StoredKey) {
        if selectedKeyIDs.contains(key.id) {
            selectedKeyIDs.remove(key.id)
        } else {
            selectedKeyIDs.insert(key.id)
        }
    }

    private func persistSelection() {
        SettingsDefaults.agentForwardingKeyIDs = selectedKeyIDs.sorted()
    }

    private func setupRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.spacing[2]) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ColorTokens.accent)
                .frame(width: 24, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.bodySemibold)
                    .foregroundStyle(ColorTokens.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(ColorTokens.textSecondary)
            }

            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func serverDisplayName(_ server: ServerRecord) -> String {
        let name = server.name.isEmpty ? server.hostname : server.name
        return "Key from \(name)"
    }
}
