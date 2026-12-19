import SwiftUI
import TerminalKit

struct ConnectionReportView: View {
    var viewModel: TerminalSessionViewModel
    private let eventStore = SessionEventStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Session") {
                    row("Server", viewModel.connectionReport.serverName)
                    row("Status", viewModel.connectionReport.lastStatus)
                    row("Effective Host", viewModel.connectionReport.effectiveHost)
                    row("Authentication", viewModel.connectionReport.authSummary)
                    row("Proxy", viewModel.connectionReport.proxySummary)
                    row("Keep-Alive", viewModel.connectionReport.keepAliveSummary)
                }

                Section("Config") {
                    row("Resolved Config", viewModel.connectionReport.configSummary)
                    row("Identity Files", viewModel.connectionReport.identitySummary)
                }

                Section("Terminal") {
                    let metrics = viewModel.terminalController.renderMetrics
                    let rendererStatus = viewModel.terminalController.rendererStatus
                    row("Renderer", rendererStatus.summary)
                    row("Preferred Renderer", rendererStatus.requested.displayName)
                    if rendererStatus.canRetryMetal {
                        Button("Retry Metal") {
                            viewModel.terminalController.retryMetalRenderer()
                        }
                        .accessibilityIdentifier("connectionReport.retryMetal")
                    }
                    row("Surface", metrics.surfaceSummary)
                    row("Surface Pixels", metrics.pixelSummary)
                    row("Transcript", ByteCountFormatter.string(fromByteCount: Int64(metrics.transcriptBytes), countStyle: .file))
                    row("Terminal Processing", metrics.processingSummary)
                    row("Frame Delivery", metrics.frameDeliverySummary)
                    if let bufferingMode = metrics.activeBufferingMode {
                        row("Metal Buffering", bufferingMode)
                    }
                }

                if let lastError = viewModel.connectionReport.lastError {
                    Section("Last Error") {
                        Text(lastError)
                            .textSelection(.enabled)
                    }
                }

                let events = eventStore.recentEvents(for: viewModel.server.id)
                if !events.isEmpty {
                    Section("Recent Events") {
                        ForEach(events) { event in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(event.kind)
                                        .font(TermexDesign.Typography.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(event.date, format: .dateTime.hour().minute().second())
                                        .font(TermexDesign.Typography.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(event.message)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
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
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
