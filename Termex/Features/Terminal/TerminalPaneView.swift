import SwiftUI
import SwiftData

struct TerminalPaneView: View {
    @Environment(\.modelContext) private var modelContext
    @StateObject private var viewModel: TerminalSessionViewModel

    let server: ServerProfile
    let onClose: () -> Void

    init(server: ServerProfile, onClose: @escaping () -> Void) {
        self.server = server
        self.onClose = onClose
        _viewModel = StateObject(wrappedValue: TerminalSessionViewModel(server: server))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TerminalSurfaceView(viewModel: viewModel)

            header
                .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
        .onAppear {
            viewModel.connect(using: modelContext)
        }
        .onDisappear {
            viewModel.disconnect()
        }
        .terminalAlerts(viewModel)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.displayName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if let status = viewModel.statusText {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .padding(6)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.6))
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var statusColor: Color {
        if viewModel.errorMessage != nil {
            return .red
        }
        if viewModel.statusText != nil {
            return .orange
        }
        return .green
    }
}
