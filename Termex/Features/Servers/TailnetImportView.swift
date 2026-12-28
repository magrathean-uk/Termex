import SwiftData
import SwiftUI

struct TailnetImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AppModeManager.self) private var appModeManager
    @Query(sort: \ServerProfile.name) private var existingServers: [ServerProfile]

    @State private var tailnet = "-"
    @State private var apiToken = ""
    @State private var username = "root"
    @State private var rememberToken = false
    @State private var list = TailnetDeviceList()
    @State private var errorMessage: String?
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tailnet", text: $tailnet)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API token", text: $apiToken)
                        .textContentType(.oneTimeCode)
                    Toggle("Remember token", isOn: $rememberToken)
                    TextField("SSH user", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        loadDevices()
                    } label: {
                        if list.isLoading {
                            ProgressView()
                        } else {
                            Label("Fetch Devices", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(list.isLoading || isTokenMissing)
                } header: {
                    Text("Tailnet")
                } footer: {
                    if appModeManager.isDemoMode {
                        Text("Demo Mode lists sample devices. Nothing is sent, and no token is needed or saved.")
                    }
                }

                if listState != .loaded || list.hasFetched || list.isLoading {
                    Section("Devices") {
                        if listState == .loaded {
                            ForEach(devices, id: \.stableID) { device in
                                deviceRow(for: device)
                            }
                        } else {
                            ImportListStatusRow(
                                state: listState,
                                loadingTitle: "Fetching devices"
                            ) { _ in
                                loadDevices()
                            }
                        }
                    }
                }

                if let outcome = list.outcome {
                    ImportOutcomeSummary(outcome: outcome)
                }

                if let summaryMessage = list.summaryMessage {
                    Text(summaryMessage)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Import Tailnet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        importSelected()
                    }
                    .disabled(isImporting || importableSelectionCount == 0)
                }
            }
            .onAppear {
                loadStoredAccount()
            }
            .onChange(of: request) {
                errorMessage = nil
                list.sourceChanged(to: request)
            }
            .onDisappear {
                list.reset()
            }
        }
    }

    private var request: TailnetImportRequest {
        TailnetImportRequest(tailnet: tailnet, apiToken: apiToken)
    }

    private var devices: [TailnetDevice] { list.devices }

    private var selectedIDs: Set<String> {
        get { list.selectedIDs }
        nonmutating set { list.selectedIDs = newValue }
    }

    private var isTokenMissing: Bool {
        !appModeManager.isDemoMode && apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var listState: ImportListState {
        if list.isLoading { return .loading }
        if let loadError = list.loadError {
            return .unavailable(
                title: "Devices Unavailable",
                message: loadError,
                recovery: .retry
            )
        }
        if list.hasFetched && devices.isEmpty {
            return .empty(message: "No devices found.")
        }
        return .loaded
    }

    private var importableSelectionCount: Int {
        devices.filter { device in
            guard let candidate = candidate(for: device) else { return false }
            return !candidate.isDuplicate && selectedIDs.contains(candidate.id)
        }.count
    }

    @ViewBuilder
    private func deviceRow(for device: TailnetDevice) -> some View {
        let candidate = candidate(for: device)
        let disabled = candidate == nil || candidate?.isDuplicate == true
        Button {
            toggle(device)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selectionIcon(for: device, candidate: candidate))
                    .foregroundStyle(disabled ? Color.secondary : Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate?.name ?? device.displayName)
                    Text(rowDetail(for: device, candidate: candidate))
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if let candidate, candidate.isDuplicate {
                        SavedBadge(savedName: candidate.savedName)
                    }
                }
            }
        }
        .disabled(disabled)
    }

    private func loadDevices() {
        errorMessage = nil
        let request = request
        let rememberToken = rememberToken
        let isDemoMode = appModeManager.isDemoMode
        list.fetch(request) {
            if !isDemoMode {
                try TailnetCredentialStore().save(
                    tailnet: request.tailnet,
                    apiToken: request.apiToken,
                    rememberToken: rememberToken
                )
            }
            return try await TailnetAPIClient(isDemoMode: isDemoMode).devices(for: request)
        } preselecting: { devices in
            let candidates = TailnetServerImportPlanner.candidates(
                from: devices,
                username: username,
                existingServers: existingServers
            )
            return Set(candidates.filter { !$0.isDuplicate }.map(\.id))
        }
    }

    private func loadStoredAccount() {
        guard !appModeManager.isDemoMode else { return }
        let store = TailnetCredentialStore()
        tailnet = store.loadTailnet()
        let token = store.loadToken()
        if !token.isEmpty {
            apiToken = token
            rememberToken = true
        }
    }

    private func importSelected() {
        isImporting = true
        errorMessage = nil
        defer { isImporting = false }

        do {
            let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            list.importSelected(username: username, savedServers: servers) { candidates in
                try ServerProfileWriter.insertImported(
                    candidates.map {
                        ServerProfile(
                            name: $0.name,
                            hostname: $0.hostname,
                            port: $0.port,
                            username: $0.username,
                            authModeRaw: AuthMode.auto.rawValue
                        )
                    },
                    context: modelContext
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func candidate(for device: TailnetDevice) -> TailnetServerImportCandidate? {
        TailnetServerImportPlanner.candidate(
            from: device,
            username: username,
            existingServers: existingServers
        )
    }

    private func toggle(_ device: TailnetDevice) {
        guard let candidate = candidate(for: device), !candidate.isDuplicate else { return }
        if selectedIDs.contains(candidate.id) {
            selectedIDs.remove(candidate.id)
        } else {
            selectedIDs.insert(candidate.id)
        }
    }

    private func selectionIcon(
        for device: TailnetDevice,
        candidate: TailnetServerImportCandidate?
    ) -> String {
        guard let candidate, !candidate.isDuplicate else {
            return "minus.square"
        }
        return selectedIDs.contains(candidate.id) ? "checkmark.square.fill" : "square"
    }

    private func rowDetail(
        for device: TailnetDevice,
        candidate: TailnetServerImportCandidate?
    ) -> String {
        guard let candidate else {
            return username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Enter an SSH user to import this device"
                : "Unavailable for SSH"
        }
        if candidate.isDuplicate {
            return SavedServerMatcher.destination(user: candidate.username, host: candidate.hostname, port: candidate.port)
        }
        let destination = SavedServerMatcher.destination(user: candidate.username, host: candidate.hostname, port: candidate.port)
        if candidate.detail.isEmpty {
            return "Tailnet · \(destination)"
        }
        return "Tailnet · \(destination) · \(candidate.detail)"
    }
}
