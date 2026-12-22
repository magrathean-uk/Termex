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

    var body: some View {
        Form {
            Section("Export") {
                SecureField("Archive Password", text: $exportPassword)
                    .textContentType(.newPassword)
                    .autocorrectionDisabled()
                SecureField("Confirm Password", text: $confirmExportPassword)
                    .textContentType(.newPassword)
                    .autocorrectionDisabled()

                Button("Export Termex Archive") {
                    exportArchive()
                }

                Text("Exports servers, keys, certificates, known hosts, and workplaces into one encrypted archive. Keychain-backed secrets stay encrypted with the password you provide. The system share sheet opens next, where you choose where the archive goes.")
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
            cleanupExportURL()
        }
    }

    private func exportArchive() {
        exportErrorMessage = nil
        importSuccessMessage = nil

        do {
            guard !exportPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TermexArchiveTransferError.emptyPassword
            }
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
        do {
            exportURL = try TermexArchiveTransfer.exportArchive(from: modelContext, password: exportPassword)
        } catch {
            exportErrorMessage = error.localizedDescription
        }
    }

    private func importArchive(from url: URL) {
        importErrorMessage = nil
        importSuccessMessage = nil

        do {
            let summary = try TermexArchiveTransfer.importArchive(from: url, password: importPassword, into: modelContext)
            importSuccessMessage = summary.summaryText
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}
