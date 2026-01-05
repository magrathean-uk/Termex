import SwiftUI

struct OnboardingView: View {
    let onFinish: () -> Void

    @StateObject private var localNetworkAccess = LocalNetworkAccessManager()

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            VStack(alignment: .leading, spacing: DesignTokens.spacing[5]) {
                TopTitleHeader(
                    title: "Welcome to Termex",
                    subtitle: "Fast SSH with secure key storage."
                )

                InsetGroupedSection {
                    featureRow(systemImage: "terminal", title: "SSH terminal", subtitle: "Run commands with full PTY support")
                    featureRow(systemImage: "clock.arrow.circlepath", title: "Command history", subtitle: "Recall and reuse recent commands")
                    featureRow(systemImage: "paintpalette", title: "Themes and fonts", subtitle: "Tune colors and typography")
                    featureRow(systemImage: "key", title: "Keys stay on-device", subtitle: "Stored in Keychain")
                }

                InsetGroupedSection {
                    Text("Local Network Access")
                        .font(.captionSemibold)
                        .foregroundStyle(ColorTokens.textSecondary)
                        .textCase(.uppercase)

                    Text("If you connect to servers on your Wi‑Fi/LAN (like 192.168.x.x), iOS will ask for Local Network permission. Termex can still connect to internet hosts without it.")
                        .font(.caption)
                        .foregroundStyle(ColorTokens.textSecondary)

                    Button {
                        localNetworkAccess.requestLocalNetworkPromptIfNeeded()
                    } label: {
                        HStack {
                            Text("Allow Local Network")
                                .font(.bodySemibold)
                            Spacer()
                            Text(statusText)
                                .font(.captionSemibold)
                                .foregroundStyle(ColorTokens.textSecondary)
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(ColorTokens.accent)

                    if case .failed = localNetworkAccess.state {
                        Text("If permission was denied, enable Local Network for Termex in Settings.")
                            .font(.caption)
                            .foregroundStyle(ColorTokens.textSecondary)
                    }
                }

                Spacer()

                Button {
                    // Trigger the prompt as part of onboarding, per spec.
                    localNetworkAccess.requestLocalNetworkPromptIfNeeded()
                    onFinish()
                } label: {
                    Text("Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(ColorTokens.accent)
            }
            .padding(DesignTokens.spacing[4])
        }
    }

    private var statusText: String {
        switch localNetworkAccess.state {
        case .idle:
            return "Not requested"
        case .requesting:
            return "Requesting…"
        case .requested:
            return "Requested"
        case .failed(let message):
            return message.isEmpty ? "Failed" : message
        }
    }

    private func featureRow(systemImage: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.spacing[2]) {
            Image(systemName: systemImage)
                .frame(width: 22)
                .foregroundStyle(ColorTokens.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.bodySemibold)
                    .foregroundStyle(ColorTokens.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(ColorTokens.textSecondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}
