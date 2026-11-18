import SwiftUI

struct DiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    private let sessionEventStore = SessionEventStore.shared
    private let diagnosticsLogStore = DiagnosticsLogStore.shared

    @AppStorage("missingLocalSecretsCount") private var missingLocalSecretsCount = 0
    @AppStorage("missingLocalSecretsSummary") private var missingLocalSecretsSummary = ""
    @State private var exportURL: URL?
    @State private var errorMessage: String?
    @State private var showingDeleteConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            diagnosticsHeader

            List {
                if missingLocalSecretsCount > 0 {
                    Section("Credential Repair") {
                        row("Missing Local Secrets", "\(missingLocalSecretsCount)")

                        if !missingLocalSecretsSummary.isEmpty {
                            Text(missingLocalSecretsSummary)
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text("Server metadata was kept. Re-enter passwords or passphrases, or re-import keys on this device before connecting.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Share") {
                    Button("Share App Diagnostics") {
                        prepareDiagnosticsExport()
                    }

                    Text("Creates a local diagnostics bundle. Nothing leaves the device until you explicitly share it.")
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Local Data") {
                    row("Session Events", "\(sessionEventStore.events.count)")
                    row("App Log Entries", "\(diagnosticsLogStore.entries.count)")
                    row("Transcript Retention", "Per-session transcript is capped locally.")
                }

                Section {
                    Button("Delete Local Diagnostics", role: .destructive) {
                        showingDeleteConfirmation = true
                    }
                } footer: {
                    Text("Deletes stored session events, app diagnostics logs, and previously generated local diagnostics bundles.")
                }
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .sheet(
            isPresented: Binding(
                get: { exportURL != nil },
                set: { if !$0 { cleanupExportURL() } }
            )
        ) {
            if let exportURL {
                ActivityView(activityItems: [exportURL])
                    .ignoresSafeArea()
            }
        }
        .alert(
            "Delete Local Diagnostics?",
            isPresented: $showingDeleteConfirmation
        ) {
            Button("Delete", role: .destructive) {
                deleteLocalDiagnostics()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes local session events, diagnostics logs, and generated diagnostics bundles.")
        }
        .alert(
            "Diagnostics Error",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        errorMessage = nil
                    }
                }
            )
        ) {
            Button("OK") {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "Unknown error")
        }
    }

    private var diagnosticsHeader: some View {
        HStack(spacing: 10) {
            diagnosticsHeaderButton("chevron.left", label: "Back") {
                dismiss()
            }
            .accessibilityIdentifier("BackButton")

            Text("Diagnostics")
                .font(TermexDesign.Typography.display)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityIdentifier("diagnostics.title")

            Color.clear
                .frame(width: 40, height: 40)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func diagnosticsHeaderButton(_ systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: TermexDesign.Icon.toolbar, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .foregroundStyle(.secondary)
        }
    }

    private func prepareDiagnosticsExport() {
        do {
            exportURL = try DiagnosticsArchiveBuilder.buildArchive(
                for: DiagnosticsArchiveRequest(
                    scopeName: "app",
                    serverID: nil,
                    connectionReport: nil,
                    transcript: nil
                )
            )
        } catch {
            errorMessage = "Failed to create diagnostics bundle: \(error.localizedDescription)"
        }
    }

    private func deleteLocalDiagnostics() {
        do {
            try DiagnosticsArchiveBuilder.clearStoredDiagnostics()
        } catch {
            errorMessage = "Failed to delete local diagnostics: \(error.localizedDescription)"
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}
