import SwiftUI

/// Two-line server row: name, then `user@host[:port]`, with an optional warning.
/// Long names and hosts truncate in the middle so distinguishing suffixes stay visible.
struct ServerRowLabel: View {
    let name: String
    let subtitle: String
    let state: ServerRowState
    var warning: String?
    var isPinned = false

    var body: some View {
        HStack(spacing: 10) {
            TermexStatusDot(
                color: dotColor,
                isPending: state == .connecting,
                accessibilityLabel: state.label
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(TermexDesign.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(TermexDesign.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let warning {
                    Text(warning)
                        .font(TermexDesign.Typography.chromeMeta)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isPinned {
                Image(systemName: "star.fill")
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.yellow)
                    .accessibilityLabel("Pinned")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var dotColor: Color {
        switch state {
        case .connected: return .green
        case .connecting: return .orange
        case .idle: return Color.secondary.opacity(0.35)
        }
    }
}
