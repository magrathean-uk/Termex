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
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.location(of: path).name)
                    .font(TermexDesign.Typography.body.monospaced().weight(.semibold))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("transfers.overwrite.filename")
                Text("in \(Self.location(of: path).folder)")
                    .font(TermexDesign.Typography.body.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("transfers.overwrite.folder")
            }
            Text("Overwrite replaces the existing file's contents. Rename keeps both. Cancel leaves the existing file as it is.")
                .font(TermexDesign.Typography.helper)
                .foregroundStyle(.secondary)
            if batchSize > 1 {
                Toggle("Apply my choice to all \(batchSize) files in this batch", isOn: $applyAll)
            }
            HStack(spacing: 12) {
                Button("Cancel") {
                    onResolve(.cancel)
                }
                .accessibilityIdentifier("transfers.overwrite.cancel")
                Spacer()
                Button(applyAll ? "Rename All \(batchSize)" : "Rename") {
                    onResolve(.rename(applyToAll: applyAll))
                }
                .accessibilityIdentifier("transfers.overwrite.rename")
                Button(applyAll ? "Replace All \(batchSize)" : "Replace This One", role: .destructive) {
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

    /// Splits a destination into the folder and file name shown in the prompt.
    static func location(of path: String, containerPath: String = NSHomeDirectory()) -> (folder: String, name: String) {
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return (folder: "the current folder", name: name) }
        return (folder: displayPath(parent, containerPath: containerPath), name: name)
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
