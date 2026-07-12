import SwiftData
import SwiftUI

struct TailnetImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ServerProfile.name) private var existingServers: [ServerProfile]

    @State private var tailnet = "-"
    @State private var apiToken = ""
    @State private var username = "root"
    @State private var rememberToken = false
    @State private var devices: [TailnetDevice] = []
    @State private var selectedIDs: Set<String> = []
    @State private var errorMessage: String?
    @State private var summaryMessage: String?
    @State private var isLoading = false
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Tailnet") {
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
                        Task { await loadDevices() }
                    } label: {
                        if isLoading {
                            ProgressView()
                        } else {
                            Label("Fetch Devices", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoading || apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !devices.isEmpty {
                    Section("Devices") {
                        ForEach(devices, id: \.stableID) { device in
                            deviceRow(for: device)
                        }
                    }
                }

                if let summaryMessage {
                    Text(summaryMessage)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Import Tailnet")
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
                    .disabled(isImporting || selectedIDs.isEmpty)
                }
            }
            .onAppear {
                loadStoredAccount()
            }
        }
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
                }
            }
        }
        .disabled(disabled)
    }

    private func loadDevices() async {
        isLoading = true
        errorMessage = nil
        summaryMessage = nil
        defer { isLoading = false }

        do {
            try TailnetCredentialStore().save(
                tailnet: tailnet,
                apiToken: apiToken,
                rememberToken: rememberToken
            )
            let fetched = try await TailnetAPIClient().devices(
                for: TailnetImportRequest(tailnet: tailnet, apiToken: apiToken)
            )
            devices = fetched
            let candidates = TailnetServerImportPlanner.candidates(
                from: fetched,
                username: username,
                existingServers: existingServers
            )
            selectedIDs = Set(candidates.filter { !$0.isDuplicate }.map(\.id))
            summaryMessage = "\(fetched.count) devices fetched, \(selectedIDs.count) ready."
        } catch {
            devices = []
            selectedIDs = []
            errorMessage = error.localizedDescription
        }
    }

    private func loadStoredAccount() {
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
            let candidates = TailnetServerImportPlanner.candidates(
                from: devices,
                username: username,
                existingServers: servers
            )
            let selected = candidates.filter { selectedIDs.contains($0.id) && !$0.isDuplicate }
            for candidate in selected {
                modelContext.insert(ServerProfile(
                    name: candidate.name,
                    hostname: candidate.hostname,
                    port: candidate.port,
                    username: candidate.username,
                    authModeRaw: AuthMode.auto.rawValue
                ))
            }
            try modelContext.save()
            summaryMessage = "\(selected.count) servers imported."
            selectedIDs = []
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
            return "Unavailable for SSH"
        }
        if candidate.isDuplicate {
            return "\(candidate.username)@\(candidate.hostname) already exists"
        }
        if candidate.detail.isEmpty {
            return "\(candidate.username)@\(candidate.hostname)"
        }
        return "\(candidate.username)@\(candidate.hostname) · \(candidate.detail)"
    }
}
