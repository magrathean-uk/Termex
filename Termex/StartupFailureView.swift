import SwiftUI

struct StartupFailureView: View {
    let errorMessage: String
    let onRetry: () -> Void
    let onReset: () -> Void

    @State private var showingResetConfirmation = false

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            VStack(alignment: .leading, spacing: DesignTokens.spacing[3]) {
                TopTitleHeader(
                    title: "Termex could not start",
                    subtitle: "Local data may be corrupted. Try again or reset local data."
                )

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(ColorTokens.textSecondary)
                        .textSelection(.enabled)
                }

                HStack(spacing: DesignTokens.spacing[2]) {
                    Button("Retry") {
                        onRetry()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ColorTokens.accent)

                    Button("Reset Local Data") {
                        showingResetConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }

                Spacer()
            }
            .padding(DesignTokens.spacing[4])
        }
        .alert("Reset local data?", isPresented: $showingResetConfirmation) {
            Button("Reset", role: .destructive) {
                onReset()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove local servers and settings on this device.")
        }
    }
}
