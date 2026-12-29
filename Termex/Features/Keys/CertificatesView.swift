import os
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class CertificateImportViewModel {
    var name: String = ""
    var certText: String = ""
    var errorMessage: String?
    /// A file was read, but its text is not in the form yet. Saving now would save the older text. Not observed:
    /// it changes before the picker has gone, when a new drawing of the form can close the form's sheet.
    @ObservationIgnored private(set) var isFilePending = false
    @ObservationIgnored private var fileGeneration = 0
    @ObservationIgnored private let updateDelay: PickedFileUpdate.Delay

    init(updateDelay: @escaping PickedFileUpdate.Delay = PickedFileUpdate.afterPickerDismissal) {
        self.updateDelay = updateDelay
    }

    /// Drops a file whose text is not in the form yet: a newer one was picked, or the form is closing.
    func discardPendingFile() {
        fileGeneration += 1
        isFilePending = false
    }

    /// What the file picker returned. A failure is shown and leaves the draft as it is.
    func filePicked(_ result: Result<[URL], any Error>) {
        do {
            if let url = try PickedFile.url(from: result) { loadFile(url: url) }
        } catch {
            errorMessage = UserFacingMessage.certificateImport(error)
        }
    }

    func loadFile(url: URL) {
        discardPendingFile()
        Log.certImport.debug(" loadFile called for \(url.lastPathComponent)")
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        Log.certImport.debug(" security scoped access = \(hasAccess)")

        let text: String
        do {
            let data = try Data(contentsOf: url)
            Log.certImport.debug(" read \(data.count) bytes")

            guard let decoded = String(data: data, encoding: .utf8) else {
                errorMessage = "Certificate file must be UTF-8 text."
                Log.certImport.debug(" ERROR - not UTF-8")
                return
            }
            text = decoded
        } catch {
            Log.certImport.debug(" ERROR - \(error.localizedDescription)")
            errorMessage = UserFacingMessage.certificateImport(error)
            return
        }

        let fileName = url.deletingPathExtension().lastPathComponent
        Log.certImport.debug(" scheduling property update for text length=\(text.count)")

        // Delay updates to avoid SwiftUI dismissing the nested import sheet after file selection.
        let generation = fileGeneration
        let draft = certText
        isFilePending = true
        updateDelay { [weak self] in
            guard let self, self.fileGeneration == generation else { return }
            isFilePending = false
            // Text that the user has changed meanwhile is newer than the file.
            guard certText == draft else { return }
            certText = text
            if name.isEmpty { name = fileName }
            errorMessage = nil
            Log.certImport.debug(" SUCCESS - loaded text length=\(text.count)")
        }
    }
}

enum CertificateImportError: Error, LocalizedError {
    case empty
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Certificate text is required."
        case .invalidFormat:
            return "This file is not a valid OpenSSH certificate."
        }
    }
}

enum CertificateImportService {
    static func importCertificate(
        name: String,
        certText: String,
        modelContext: ModelContext,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> CertificateRecord {
        let trimmed = certText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CertificateImportError.empty
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = OpenSSHPublicKeyParser.parseCertificate(trimmed) else {
            if let type = OpenSSHPublicKeyParser.unsupportedCertificateType(trimmed) {
                throw UnsupportedCertificateTypeError(type: type)
            }
            throw CertificateImportError.invalidFormat
        }

        let resolvedName =
            trimmedName.isEmpty
                ? (parsed.comment ?? parsed.principals.first ?? parsed.type) : trimmedName
        let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: parsed.data)
        let record = CertificateRecord(
            name: resolvedName,
            certType: parsed.type,
            publicKeyData: parsed.data,
            fingerprint: fingerprint,
            comment: parsed.comment,
            principalsData: try? JSONEncoder().encode(parsed.principals),
            validAfter: parsed.validAfter,
            validBefore: parsed.validBefore,
            signerKeyID: parsed.signerFingerprint
        )

        if let keys = try? modelContext.fetch(FetchDescriptor<KeyRecord>()) {
            CertificateLinks.attach([record], to: keys)
        }

        modelContext.insert(record)
        do {
            try save(modelContext)
        } catch {
            // Otherwise the certificate stays in the list and is saved with the next change.
            modelContext.rollback()
            throw error
        }
        return record
    }
}

struct CertificatesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CertificateRecord.name) private var certificates: [CertificateRecord]
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @State private var pendingDeletion: PendingDeletion?
    @State private var deletionError: String?

    /// Holds the dialog's text, so the dialog never reads a record that is already deleted.
    private struct PendingDeletion {
        let certificate: CertificateRecord
        let title: String
        let message: String
    }

    var body: some View {
        List {
            if certificates.isEmpty {
                ContentUnavailableView {
                    Label("No Certificates", systemImage: "doc.text")
                } description: {
                    Text("Import an OpenSSH certificate to authenticate with CA-signed hosts.")
                } actions: {
                    NavigationLink {
                        CertificateImportView()
                    } label: {
                        Label("Import Certificate", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("certificates.importFromEmpty")
                }
            } else {
                ForEach(certificates) { cert in
                    VStack(alignment: .leading, spacing: 4) {
                        TermexRowLabel(
                            cert.displayName,
                            subtitle: cert.certType,
                            meta: cert.fingerprint.map { "SHA256:\($0)" }
                        )
                        if isAttached(cert) {
                            StatusBadge(text: "Attached", color: .blue)
                        }
                        let principals = cert.principals
                        if !principals.isEmpty {
                            Text("Principals: \(principals.joined(separator: ", "))")
                                .font(TermexDesign.Typography.chromeMeta)
                                .foregroundStyle(.secondary)
                        }
                        if let validAfter = cert.validAfter, let validBefore = cert.validBefore {
                            Text("Valid: \(validAfter.formatted()) → \(validBefore.formatted())")
                                .font(TermexDesign.Typography.chromeMeta)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            confirmDeletion(of: cert)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle("Certificates")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    CertificateImportView()
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .confirmationDialog(
            pendingDeletion?.title ?? "Delete certificate?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { pending in
            Button("Delete Certificate", role: .destructive) {
                pendingDeletion = nil
                delete(pending.certificate)
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { pending in
            Text(pending.message)
        }
        .alert("Could Not Delete Certificate", isPresented: Binding(
            get: { deletionError != nil },
            set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) { deletionError = nil }
        } message: {
            Text(deletionError ?? "Please try again.")
        }
    }

    private func confirmDeletion(of cert: CertificateRecord) {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            pendingDeletion = PendingDeletion(
                certificate: cert,
                title: "Delete \(cert.displayName)?",
                message: KeyIdentityPresentation.certificateDeletionMessage(
                    servers: KeyIdentityPresentation.serverNames(using: cert, keys: keys, in: servers),
                    keepsCopy: certificates.contains { $0.id == cert.id && $0.persistentModelID != cert.persistentModelID },
                    syncMode: TermexModelContainerFactory.launchSyncMode
                )
            )
        } catch {
            deletionError = error.localizedDescription
        }
    }

    private func delete(_ cert: CertificateRecord) {
        do {
            try CredentialRepair.deleteCertificate(cert, in: modelContext)
        } catch {
            Log.general.error("Failed to delete certificate: \(error.localizedDescription, privacy: .private)")
            deletionError = error.localizedDescription
        }
    }

    private func isAttached(_ cert: CertificateRecord) -> Bool {
        keys.contains { $0.certificateIDs.contains(cert.id) }
    }
}

struct CertificateImportView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var viewModel = CertificateImportViewModel()
    @State private var showingFileImporter = false
    private let onImported: ((CertificateRecord) -> Void)?

    init(onImported: ((CertificateRecord) -> Void)? = nil) {
        self.onImported = onImported
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        Form {
            Section("Certificate") {
                TextField("Name", text: $viewModel.name)
                    .textContentType(.none)
                    .autocorrectionDisabled()
                TextEditor(text: $viewModel.certText)
                    .frame(minHeight: 140)
                    .font(TermexDesign.Typography.caption.monospaced())
                    .autocorrectionDisabled()
                Button("Import From File") {
                    showingFileImporter = true
                }
            }

            if let error = viewModel.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle("Import Certificate")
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
            viewModel.filePicked(result)
        }
        .onDisappear { viewModel.discardPendingFile() }
    }

    private func save() {
        guard !viewModel.isFilePending else { return }
        Log.certImport.debug(" save() called")
        viewModel.errorMessage = nil
        let trimmed = viewModel.certText.trimmingCharacters(in: .whitespacesAndNewlines)
        Log.certImport.debug(" parsing certificate, text length=\(trimmed.count)")
        do {
            let record = try CertificateImportService.importCertificate(
                name: viewModel.name,
                certText: trimmed,
                modelContext: modelContext
            )
            Log.certImport.debug(" SUCCESS - certificate saved to database")
            onImported?(record)
            dismiss()
        } catch {
            viewModel.errorMessage = UserFacingMessage.certificateImport(error)
            Log.certImport.debug(" ERROR - save failed: \(error.localizedDescription)")
            return
        }
    }
}
