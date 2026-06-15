import os
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class CertificateImportViewModel {
    var name: String = ""
    var certText: String = ""
    var errorMessage: String?

    func loadFile(url: URL) {
        Log.certImport.debug(" loadFile called for \(url.lastPathComponent)")
        // Need security-scoped access for sandboxed apps
        let hasAccess = url.startAccessingSecurityScopedResource()
        Log.certImport.debug(" security scoped access = \(hasAccess)")

        let text: String
        do {
            let data = try Data(contentsOf: url)
            Log.certImport.debug(" read \(data.count) bytes")
            if hasAccess { url.stopAccessingSecurityScopedResource() }

            guard let decoded = String(data: data, encoding: .utf8) else {
                errorMessage = "Certificate file must be UTF-8 text."
                Log.certImport.debug(" ERROR - not UTF-8")
                return
            }
            text = decoded
        } catch {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
            Log.certImport.debug(" ERROR - \(error.localizedDescription)")
            errorMessage = error.localizedDescription
            return
        }

        let fileName = url.deletingPathExtension().lastPathComponent
        Log.certImport.debug(" scheduling property update for text length=\(text.count)")

        // Delay property updates to avoid SwiftUI sheet dismissal bug
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            Log.certImport.debug(" executing delayed property update")
            self?.certText = text
            if self?.name.isEmpty == true {
                self?.name = fileName
            }
            self?.errorMessage = nil
            Log.certImport.debug(" SUCCESS - loaded cert")
        }
    }
}

enum CertificateImportService {
    static func importCertificate(
        name: String,
        certText: String,
        modelContext: ModelContext
    ) throws -> CertificateRecord {
        let trimmed = certText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "Termex.CertificateImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Certificate text is required.",
            ])
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = OpenSSHPublicKeyParser.parseCertificate(trimmed)

        let record: CertificateRecord
        if let parsed {
            let resolvedName =
                trimmedName.isEmpty
                    ? (parsed.comment ?? parsed.principals.first ?? parsed.type) : trimmedName
            let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: parsed.data)
            record = CertificateRecord(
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

            if let subjectFingerprint = parsed.subjectFingerprint {
                let descriptor = FetchDescriptor<KeyRecord>()
                if let keys = try? modelContext.fetch(descriptor) {
                    for key in keys {
                        let keyFingerprint =
                            key.fingerprint
                                ?? key.publicKeyData.map { OpenSSHPublicKeyParser.fingerprint(for: $0) }
                        if keyFingerprint == subjectFingerprint {
                            var ids = key.certificateIDs
                            if !ids.contains(record.id) {
                                ids.append(record.id)
                                key.certificateIDs = ids
                            }
                            break
                        }
                    }
                }
            }
        } else {
            let components = trimmed.split(separator: " ", maxSplits: 2)
            let certType = components.first.map(String.init) ?? "unknown"
            let resolvedName = trimmedName.isEmpty ? certType : trimmedName
            record = CertificateRecord(
                name: resolvedName,
                certType: certType,
                publicKeyData: Data(trimmed.utf8)
            )
        }

        modelContext.insert(record)
        try modelContext.save()
        return record
    }
}

struct CertificatesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CertificateRecord.name) private var certificates: [CertificateRecord]
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]

    var body: some View {
        List {
            if certificates.isEmpty {
                ContentUnavailableView {
                    Label("No Certificates", systemImage: "checkmark.seal")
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
                        if !cert.principals.isEmpty {
                            Text("Principals: \(cert.principals.joined(separator: ", "))")
                                .font(TermexDesign.Typography.chromeMeta)
                                .foregroundStyle(.secondary)
                        }
                        if let validAfter = cert.validAfter, let validBefore = cert.validBefore {
                            Text("Valid: \(validAfter.formatted()) → \(validBefore.formatted())")
                                .font(TermexDesign.Typography.chromeMeta)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            delete(cert)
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
    }

    private func delete(_ cert: CertificateRecord) {
        do {
            let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            // Remove cert reference from any keys
            for key in keys {
                if key.certificateIDs.contains(cert.id) {
                    var ids = key.certificateIDs
                    ids.removeAll { $0 == cert.id }
                    key.certificateIDs = ids
                }
            }
            for server in servers {
                _ = server.removePreferredCertificateID(cert.id)
            }
            modelContext.delete(cert)
            try modelContext.save()
        } catch {
            Log.general.error("Failed to delete certificate: \(error.localizedDescription, privacy: .private)")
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
                    .font(.system(.footnote, design: .monospaced))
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
            if case let .success(urls) = result, let url = urls.first {
                viewModel.loadFile(url: url)
            }
        }
    }

    private func save() {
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
            viewModel.errorMessage = "Failed to save certificate: \(error.localizedDescription)"
            Log.certImport.debug(" ERROR - save failed: \(error.localizedDescription)")
            return
        }
    }
}
