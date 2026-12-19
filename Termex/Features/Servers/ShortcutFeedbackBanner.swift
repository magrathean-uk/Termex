import SwiftUI

/// Shows progress and the final outcome of a Siri or Shortcuts request.
/// Failures stay until dismissed; progress and success clear themselves.
struct ShortcutFeedbackBanner: View {
    private let center = ShortcutFeedbackCenter.shared

    var body: some View {
        if let message = center.current {
            HStack(spacing: 8) {
                switch message.kind {
                case .progress:
                    ProgressView()
                case .success:
                    Image(systemName: "checkmark.circle")
                case .failure:
                    Image(systemName: "exclamationmark.triangle")
                }
                Text(message.text)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if message.kind == .failure {
                    Button("Dismiss") {
                        center.dismiss(messageID: message.id)
                    }
                    .font(.footnote)
                }
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shortcut.feedback")
            .task(id: message.id) {
                guard message.kind != .failure else { return }
                // Progress that never resolves is cleared too; the expiry
                // watcher reports that case as a failure.
                let seconds: UInt64 = message.kind == .success ? 5 : 150
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                if Task.isCancelled { return }
                center.dismiss(messageID: message.id)
            }
        }
    }
}
