import SwiftUI

/// Welcome screen shown on first app launch
struct OnboardingView: View {
    let onContinue: () -> Void
    var onDemoMode: (() -> Void)?
    @State private var demoTapCount = 0
    
    var body: some View {
        VStack(spacing: 32) {
            Spacer()

            // App Icon
            Image("AppIconOnboarding")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 12, x: 0, y: 6)
                .padding(.bottom, 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    handleDemoTap()
                }

            // Title
            Text("Welcome to Termex")
                .font(.largeTitle)
                .fontWeight(.bold)

            // Subtitle
            Text("Your powerful SSH terminal for iOS")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Spacer()

            // Feature List
            VStack(alignment: .leading, spacing: 16) {
                FeatureRow(
                    icon: "server.rack",
                    title: "Connect Anywhere",
                    description: "SSH into any server from your device"
                )
                FeatureRow(
                    icon: "key.fill",
                    title: "Secure Keys",
                    description: "Import and manage SSH keys securely"
                )
                FeatureRow(
                    icon: "rectangle.split.3x1",
                    title: "Multi-Terminal",
                    description: "Work with multiple sessions at once"
                )
                FeatureRow(
                    icon: "arrow.left.arrow.right",
                    title: "Port Forwarding",
                    description: "Local and remote port forwarding support"
                )
            }
            .padding(.horizontal)

            Spacer()

            // Continue Button
            Button(action: onContinue) {
                Text("Get Started")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(
                        LinearGradient(
                            colors: [.blue, .cyan],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .systemBackground))
    }

    private func handleDemoTap() {
        demoTapCount += 1
        if demoTapCount >= 5 {
            demoTapCount = 0
            onDemoMode?()
        }
    }
}

// MARK: - Feature Row

private struct FeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.blue)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    OnboardingView(onContinue: {}, onDemoMode: {})
}
