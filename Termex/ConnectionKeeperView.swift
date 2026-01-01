import Foundation
import SwiftUI

struct ConnectionKeeperView: View {
    @AppStorage(SettingsDefaults.saveConnectionHistoryKey) private var saveConnectionHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Connection Keeper")
            InsetGroupedSection {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[1]) {
                    SettingsToggleRow(
                        icon: "clock.arrow.circlepath",
                        title: "Save Connection History",
                        subtitle: "Log recent sessions",
                        isOn: $saveConnectionHistory,
                        isEnabled: canWriteHistory
                    )
                    .padding(.vertical, DesignTokens.spacing[1])

                    Text("Enabling this logs when and where connections occur and keeps the session alive in the background.")
                        .font(.footnote)
                        .foregroundStyle(ColorTokens.textSecondary)
                        .padding(.bottom, DesignTokens.spacing[1])

                    if !canWriteHistory {
                        Text("Storage access is required to save history.")
                            .font(.footnote)
                            .foregroundStyle(ColorTokens.textSecondary)
                            .padding(.bottom, DesignTokens.spacing[1])
                    }
                }
            }
        }
    }

    private var canWriteHistory: Bool {
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        return FileManager.default.isWritableFile(atPath: url.path)
    }
}
