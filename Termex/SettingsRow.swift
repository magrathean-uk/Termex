import SwiftUI

struct SettingsRowLabel: View {
    let icon: String
    let title: String
    let subtitle: String?
    let trailingText: String?
    let showsChevron: Bool

    init(
        icon: String,
        title: String,
        subtitle: String? = nil,
        trailingText: String? = nil,
        showsChevron: Bool = false
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.trailingText = trailingText
        self.showsChevron = showsChevron
    }

    var body: some View {
        HStack(spacing: DesignTokens.spacing[2]) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ColorTokens.accent)
                .frame(width: 24, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.bodySemibold)
                    .foregroundStyle(ColorTokens.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(ColorTokens.textSecondary)
                }
            }

            Spacer()

            if let trailingText {
                Text(trailingText)
                    .font(.caption)
                    .foregroundStyle(ColorTokens.textSecondary)
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.captionSemibold)
                    .foregroundStyle(ColorTokens.textSecondary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct SettingsToggleRow: View {
    let icon: String
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool
    var isEnabled: Bool = true

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsRowLabel(icon: icon, title: title, subtitle: subtitle)
        }
        .toggleStyle(SwitchToggleStyle(tint: ColorTokens.accent))
        .disabled(!isEnabled)
    }
}

struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(ColorTokens.separator)
            .frame(height: 1)
    }
}
