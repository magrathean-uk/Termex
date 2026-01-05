import SwiftUI

struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: DesignTokens.spacing[2]) {
            Image(systemName: "terminal")
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(ColorTokens.accent)

            Text("No servers yet")
                .font(.heading)
                .foregroundStyle(ColorTokens.textPrimary)

            Text("Add a server to start an SSH session.")
                .font(.body)
                .foregroundStyle(ColorTokens.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.spacing[2])
    }
}
