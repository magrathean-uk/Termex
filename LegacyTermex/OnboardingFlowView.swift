import SwiftUI

struct OnboardingFlowView: View {
    let onFinish: () -> Void
    let onSkip: () -> Void
    let onCancel: () -> Void

    @State private var stepIndex = 0
    @StateObject private var localNetworkAccess = LocalNetworkAccessManager()

    private let totalSteps = 4

    var body: some View {
        NavigationStack {
            ZStack {
                ColorTokens.background.ignoresSafeArea()

                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    stepHeader
                    stepContent
                    Spacer()
                    stepControls
                }
                .padding(DesignTokens.spacing[4])
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close onboarding")
                }
                if stepIndex < totalSteps - 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Skip") {
                            onSkip()
                        }
                        .accessibilityLabel("Skip onboarding")
                    }
                }
            }
        }
    }

    private var stepHeader: some View {
        HStack {
            Text("Step \(stepIndex + 1) of \(totalSteps)")
                .font(.footnoteSemibold)
                .foregroundStyle(ColorTokens.textSecondary)
            Spacer()
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch stepIndex {
        case 0:
            VStack(alignment: .leading, spacing: DesignTokens.spacing[3]) {
                TopTitleHeader(
                    title: "Welcome to Termex",
                    subtitle: "A focused SSH terminal for iPhone and iPad."
                )

                InsetGroupedSection {
                    featureRow(systemImage: "terminal", title: "Fast SSH", subtitle: "Low-latency terminal sessions")
                    featureRow(systemImage: "key", title: "Secure keys", subtitle: "Credentials stored in Keychain")
                    featureRow(systemImage: "paintpalette", title: "Themes", subtitle: "Tune colors and fonts")
                }
            }
        case 1:
            VStack(alignment: .leading, spacing: DesignTokens.spacing[3]) {
                TopTitleHeader(
                    title: "Add your first server",
                    subtitle: "Have these details ready."
                )

                InsetGroupedSection {
                    featureRow(systemImage: "globe", title: "Hostname or IP", subtitle: "e.g. 192.168.0.10")
                    featureRow(systemImage: "person", title: "Username", subtitle: "Your SSH user")
                    featureRow(systemImage: "lock", title: "Auth method", subtitle: "Password or key")
                    featureRow(systemImage: "number", title: "Port", subtitle: "Defaults to 22")
                }
            }
        case 2:
            VStack(alignment: .leading, spacing: DesignTokens.spacing[3]) {
                TopTitleHeader(
                    title: "Permissions",
                    subtitle: "Local Network helps discover LAN hosts."
                )

                InsetGroupedSection {
                    Text("If you connect to servers on your Wi‑Fi/LAN, iOS will ask for Local Network permission. Termex can still connect to internet hosts without it.")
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
            }
        default:
            VStack(alignment: .leading, spacing: DesignTokens.spacing[3]) {
                TopTitleHeader(
                    title: "Ready to connect",
                    subtitle: "Create your first server now."
                )

                InsetGroupedSection {
                    featureRow(systemImage: "plus.circle", title: "Add Server", subtitle: "Enter host details and connect")
                    featureRow(systemImage: "bolt", title: "Launch fast", subtitle: "Open a terminal in seconds")
                }
            }
        }
    }

    private var stepControls: some View {
        HStack(spacing: DesignTokens.spacing[2]) {
            if stepIndex > 0 {
                Button("Back") {
                    stepIndex -= 1
                }
                .buttonStyle(.bordered)
                .tint(ColorTokens.surface)
            }

            Spacer()

            Button(stepIndex == totalSteps - 1 ? "Continue" : "Next") {
                if stepIndex == totalSteps - 1 {
                    onFinish()
                } else {
                    stepIndex += 1
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(ColorTokens.accent)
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
