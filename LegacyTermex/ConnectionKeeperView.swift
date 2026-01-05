import SwiftUI

struct ConnectionKeeperView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Connection Keeper")
            InsetGroupedSection {
                Text("Connection history isn't available in this build yet.")
                    .font(.footnote)
                    .foregroundStyle(ColorTokens.textSecondary)
                    .padding(.vertical, DesignTokens.spacing[1])
            }
        }
    }
}
