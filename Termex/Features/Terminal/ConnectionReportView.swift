import SwiftUI

struct ConnectionReportView: View {
    let report: ConnectionReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Session") {
                    row("Server", report.serverName)
                    row("Status", report.lastStatus)
                    row("Effective Host", report.effectiveHost)
                    row("Authentication", report.authSummary)
                    row("Proxy", report.proxySummary)
                    row("Keep-Alive", report.keepAliveSummary)
                }

                Section("Config") {
                    row("Resolved Config", report.configSummary)
                    row("Identity Files", report.identitySummary)
                }

                if let lastError = report.lastError {
                    Section("Last Error") {
                        Text(lastError)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Connection Report")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
