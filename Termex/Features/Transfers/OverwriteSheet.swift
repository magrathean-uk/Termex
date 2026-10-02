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
                .accessibilityIdentifier("transfers.overwrite.title")
            Text(Self.displayPath(path))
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
                .accessibilityIdentifier("transfers.overwrite.cancel")
                Spacer()
                Button("Rename") {
                    onResolve(.rename(applyToAll: applyAll))
                }
                .accessibilityIdentifier("transfers.overwrite.rename")
                Button("Overwrite") {
                    onResolve(.overwrite(applyToAll: applyAll))
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("transfers.overwrite.overwrite")
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transfers.overwriteSheet")
    }

    /// Local destinations live in the app container, whose absolute path is
    /// long and meaningless to people; show them from the container instead
    /// (`Downloads/report.txt`). Remote paths are shown as they are.
    static func displayPath(_ path: String, containerPath: String = NSHomeDirectory()) -> String {
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let container = URL(fileURLWithPath: containerPath).resolvingSymlinksInPath().path
        let prefix = container.hasSuffix("/") ? container : container + "/"
        guard file.hasPrefix(prefix), file.count > prefix.count else { return path }
        return String(file.dropFirst(prefix.count))
    }
}
