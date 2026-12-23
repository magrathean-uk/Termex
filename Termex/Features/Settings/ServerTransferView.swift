import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ServerTransferView: View {
    @Environment(\.modelContext) private var modelContext

    @State private var exportPassword = ""
    @State private var confirmExportPassword = ""
    @State private var importPassword = ""
    @State private var exportErrorMessage: String?
    @State private var importErrorMessage: String?
    @State private var importSuccessMessage: String?
    @State private var exportURL: URL?
    @State private var exportWarning: String?
    @State private var showingImporter = false
    /// The running export or import; only one runs at a time.
    @State private var work: Task<Void, Never>?

    var body: some View {
        Form {
            Section("Export") {
                SecureField("Archive Password", text: $exportPassword)
                    .textContentType(.newPassword)
                    .autocorrectionDisabled()
                SecureField("Confirm Password", text: $confirmExportPassword)
                    .textContentType(.newPassword)
                    .autocorrectionDisabled()
                Text(passwordHint)
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)

                Button("Export Termex Archive") {
                    exportArchive()
                }
                .disabled(work != nil)

                Text("Exports servers with their settings, keys, certificates, known hosts, workplaces and snippets into one encrypted archive. Keychain-backed secrets stay encrypted with the password you provide. The system share sheet opens next, where you choose where the archive goes.")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)

                Text("App settings are not included, and Secure Enclave keys work only on the device that made them. Without the password, the file still shows its date, the app version and how many items it holds. Older versions of Termex import the archive without the connection type, terminal options and other per-server settings, and without snippets.")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)

                if let exportErrorMessage {
                    Text(exportErrorMessage)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Import") {
                SecureField("Archive Password", text: $importPassword)
                    .textContentType(.password)
                    .autocorrectionDisabled()

                Button("Import Termex Archive") {
                    showingImporter = true
                }
                .disabled(work != nil)

                Text("Import updates records with the same IDs and saves the archive's secrets to this device. Host keys and keys this device already holds are never replaced by different ones, and a server whose route (host, port, username, jump host chain or ssh_config alias) changes without a password has its saved password binding cleared; add the password again in the server's settings.")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)

                if let importSuccessMessage {
                    Text(importSuccessMessage)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                }

                if let importErrorMessage {
                    Text(importErrorMessage)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.red)
                }
            }

            if work != nil {
                ProgressView("Working on the archive…")
            }
        }
        .navigationTitle("Server Transfer")
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                importArchive(from: url)
            case .failure(let error):
                importErrorMessage = error.localizedDescription
            }
        }
        .alert(
            "Archive Will Be Incomplete",
            isPresented: Binding(
                get: { exportWarning != nil },
                set: { if !$0 { exportWarning = nil } }
            )
        ) {
            Button("Export Anyway") {
                writeArchive()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(exportWarning ?? "")
        }
        .sheet(
            isPresented: Binding(
                get: { exportURL != nil },
                set: { if !$0 { cleanupExportURL() } }
            )
        ) {
            if let exportURL {
                ActivityView(activityItems: [exportURL])
            }
        }
        .onDisappear {
            work?.cancel()
            cleanupExportURL()
        }
    }

    private var passwordHint: String {
        let minimum = TermexArchiveTransfer.minimumExportPasswordLength
        let count = exportPassword.trimmingCharacters(in: .whitespacesAndNewlines).count
        guard count > 0, count < minimum else {
            return "At least \(minimum) characters. A longer password is harder to guess for anyone who gets the file."
        }
        return "Too short: \(count) of at least \(minimum) characters."
    }

    private func start(_ operation: @escaping @MainActor () async -> Void) {
        guard work == nil else { return }
        work = Task {
            await operation()
            work = nil
        }
    }

    private func exportArchive() {
        exportErrorMessage = nil
        importSuccessMessage = nil

        do {
            _ = try TermexArchiveTransfer.validatedExportPassword(exportPassword)
            guard exportPassword == confirmExportPassword else {
                throw TermexArchiveTransferError.passwordMismatch
            }

            exportWarning = try TermexArchiveTransfer.exportWarning(from: modelContext)
            if exportWarning == nil {
                writeArchive()
            }
        } catch {
            exportErrorMessage = error.localizedDescription
        }
    }

    private func writeArchive() {
        let password = exportPassword
        start {
            do {
                exportURL = try await TermexArchiveTransfer.exportArchiveInBackground(
                    from: modelContext, password: password
                )
            } catch is CancellationError {
                // The screen closed. No archive was kept.
            } catch {
                exportErrorMessage = error.localizedDescription
            }
        }
    }

    private func importArchive(from url: URL) {
        importErrorMessage = nil
        importSuccessMessage = nil

        let password = importPassword
        start {
            do {
                let summary = try await TermexArchiveTransfer.importArchiveInBackground(
                    from: url, password: password, into: modelContext
                )
                importSuccessMessage = summary.summaryText
            } catch is CancellationError {
                importErrorMessage = "The import stopped because this screen was closed. Nothing was changed."
            } catch {
                importErrorMessage = error.localizedDescription
            }
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}
