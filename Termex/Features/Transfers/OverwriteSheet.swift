import SwiftUI

struct OverwriteSheet: View {
    let path: String
    let batchSize: Int
    let onResolve: (OverwritePolicy.UIDecision) -> Void

    @State private var applyAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("File already exists")
                .font(TermexDesign.Typography.display)
            Text(path)
                .font(TermexDesign.Typography.body.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
            if batchSize > 1 {
                Toggle("Apply to all \(batchSize) remaining files", isOn: $applyAll)
            }
            HStack(spacing: 12) {
                Button("Cancel") {
                    onResolve(.cancel)
                }
                Spacer()
                Button("Rename") {
                    onResolve(.rename(applyToAll: applyAll))
                }
                Button("Overwrite") {
                    onResolve(.overwrite(applyToAll: applyAll))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .presentationDetents([.medium])
        .accessibilityIdentifier("transfers.overwriteSheet")
    }
}
