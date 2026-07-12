import SwiftUI

struct PreTransferWarningSheet: View {
    let fileName: String
    let bytesTotal: Int64
    let serverID: String
    let onProceed: (_ dontShowAgain: Bool) -> Void
    let onCancel: () -> Void

    @State private var dontShowAgain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Large transfer")
                .font(TermexDesign.Typography.display)
            Text("Uploading \(fileName) (\(byteCountFormatted(bytesTotal))) to \(serverID).")
            Text("Keep Termex open for best speed. If the network drops or the app pauses, Termex will keep resumable progress and retry when it can.")
                .foregroundStyle(.secondary)
            Toggle("Don't show this again", isOn: $dontShowAgain)
            HStack {
                Button("Cancel", action: onCancel)
                Spacer()
                Button("Upload") {
                    onProceed(dontShowAgain)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .presentationDetents([.medium])
        .accessibilityIdentifier("transfers.preTransferWarning")
    }

    private func byteCountFormatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
