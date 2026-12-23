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
                    if viewModel.isConnected, let kind = viewModel.establishedSessionKind {
                        row("Session Kind", kind.label)
                    }
                    row("Active Forwards", "\(viewModel.confirmedForwardCount)")
                    row("Device Conditions", Self.environmentSummary(viewModel.environmentalStatus))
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
                    row("Grid", Self.gridSummary(viewModel.terminalController.terminalSize))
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
                                        .font(TermexDesign.Typography.metadata)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(event.date, format: .dateTime.hour().minute().second())
                                        .font(TermexDesign.Typography.metadata)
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
            .screenTitleStyle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// Actual columns and rows, or "Unknown" before the terminal has reported a size.
    static func gridSummary(_ size: (columns: Int, rows: Int)?) -> String {
        guard let size, size.columns > 0, size.rows > 0 else { return "Unknown" }
        return "\(size.columns) × \(size.rows)"
    }

    /// Local conditions only: this says nothing about whether the server connection is alive.
    static func environmentSummary(_ status: TerminalSessionEngine.EnvironmentalStatus) -> String {
        let level: String
        switch status {
        case .good: level = "Good"
        case .moderate: level = "Moderate"
        case .poor: level = "Poor"
        }
        return "\(level) (not a connection check)"
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(TermexDesign.Typography.metadata)
                .foregroundStyle(.secondary)
            Text(value)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
