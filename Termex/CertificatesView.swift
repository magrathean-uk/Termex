import SwiftUI
import SwiftData
import Combine
import UniformTypeIdentifiers

@MainActor
final class CertificateImportViewModel: ObservableObject {
    @Published var name: String = ""
    @Published var certText: String = ""
    @Published var errorMessage: String?

    func loadFile(url: URL) {
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                errorMessage = "Certificate file must be UTF-8 text."
                return
            }
            certText = text
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct CertificatesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CertificateRecord.name) private var certificates: [CertificateRecord]
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @State private var showingImporter = false

    var body: some View {
        List {
            if certificates.isEmpty {
                Text("No certificates imported.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(certificates) { cert in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(cert.displayName)
                            .font(.headline)
                        Text(cert.certType)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let fingerprint = cert.fingerprint {
                            Text("SHA256:\(fingerprint)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if isAttached(cert) {
                            StatusBadge(text: "Attached", color: .blue)
                        }
                        if !cert.principals.isEmpty {
                            Text("Principals: \(cert.principals.joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let validAfter = cert.validAfter, let validBefore = cert.validBefore {
                            Text("Valid: \(validAfter.formatted()) → \(validBefore.formatted())")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete(perform: delete)
            }
        }
        .navigationTitle("Certificates")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingImporter = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingImporter) {
            CertificateImportView()
        }
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let cert = certificates[index]
            modelContext.delete(cert)
        }
        try? modelContext.save()
    }

    private func isAttached(_ cert: CertificateRecord) -> Bool {
        keys.contains { $0.certificateIDs.contains(cert.id) }
    }
}

struct CertificateImportView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @StateObject private var viewModel = CertificateImportViewModel()
    @State private var showingFileImporter = false
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]

    var body: some View {
        NavigationStack {
            Form {
                Section("Certificate") {
                    TextField("Name", text: $viewModel.name)
                    TextEditor(text: $viewModel.certText)
                        .frame(minHeight: 140)
                        .font(.system(.footnote, design: .monospaced))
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.data, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        viewModel.loadFile(url: url)
                    }
                case .failure(let error):
                    viewModel.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func save() {
        viewModel.errorMessage = nil
        let trimmed = viewModel.certText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            viewModel.errorMessage = "Certificate text is required."
            return
        }

        guard let parsed = OpenSSHPublicKeyParser.parseCertificate(trimmed) else {
            viewModel.errorMessage = "Invalid OpenSSH certificate format."
            return
        }

        let supportedTypes: Set<String> = [
            "ssh-ed25519-cert-v01@openssh.com",
            "ecdsa-sha2-nistp256-cert-v01@openssh.com",
            "ssh-rsa-cert-v01@openssh.com"
        ]
        guard supportedTypes.contains(parsed.type) else {
            viewModel.errorMessage = "Certificate type not supported yet."
            return
        }

        let trimmedName = viewModel.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedName.isEmpty ? (parsed.comment ?? parsed.principals.first ?? parsed.type) : trimmedName
        let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: parsed.data)
        let record = CertificateRecord(
            name: name,
            certType: parsed.type,
            publicKeyData: parsed.data,
            fingerprint: fingerprint,
            comment: parsed.comment,
            principalsData: try? JSONEncoder().encode(parsed.principals),
            validAfter: parsed.validAfter,
            validBefore: parsed.validBefore,
            signerKeyID: parsed.signerFingerprint
        )
        modelContext.insert(record)

        if let subjectFingerprint = parsed.subjectFingerprint {
            for key in keys {
                let keyFingerprint = key.fingerprint ?? key.publicKeyData.map { OpenSSHPublicKeyParser.fingerprint(for: $0) }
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
        try? modelContext.save()
        dismiss()
    }
}
