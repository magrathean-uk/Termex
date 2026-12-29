import SwiftUI

/// Confirms a whole upload batch: count, size, server, destination folder and optional per-file detail.
/// Also asks for the folder when the current one cannot be trusted.
struct PreTransferWarningSheet: View {
    let prompt: UploadPrompt
    let onConfirm: (_ dontShowAgain: Bool, _ folder: String?) -> Void
    let onCancel: () -> Void

    @State private var dontShowAgain = false
    @State private var folder: String
    private let maxListedItems = 50

    init(
        prompt: UploadPrompt,
        onConfirm: @escaping (_ dontShowAgain: Bool, _ folder: String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.prompt = prompt
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _folder = State(initialValue: prompt.suggestedFolder)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(prompt.showsLargeTransferWarning ? "Large transfer" : "Confirm upload")
                    .font(TermexDesign.Typography.display)
                Text(Self.summary(for: prompt))
                    .accessibilityIdentifier("transfers.preTransferWarning.summary")

                if prompt.needsFolderChoice {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Remote folder")
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                        TextField("Remote folder", text: $folder)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(TermexDesign.Typography.body.monospaced())
                            .accessibilityIdentifier("transfers.preTransferWarning.folder")
                        Text(Self.folderNotice(for: prompt))
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                    }
                }

                DisclosureGroup("Files (\(prompt.count))") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(prompt.items.prefix(maxListedItems).enumerated()), id: \.offset) { _, item in
                            HStack {
                                Text(RemoteNameDisplay.name(item.url.lastPathComponent))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(Self.byteCountFormatted(item.bytes))
                                    .foregroundStyle(.secondary)
                            }
                            .font(TermexDesign.Typography.helper)
                        }
                        if prompt.count > maxListedItems {
                            Text("and \(prompt.count - maxListedItems) more")
                                .font(TermexDesign.Typography.helper)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if prompt.showsLargeTransferWarning {
                    Text("Keep Termex open for best speed. If the network drops or the app pauses, Termex will keep resumable progress and retry when it can.")
                        .foregroundStyle(.secondary)
                    Toggle("Don't show this again", isOn: $dontShowAgain)
                }

                HStack {
                    Button("Cancel", action: onCancel)
                        .accessibilityIdentifier("transfers.preTransferWarning.cancel")
                    Spacer()
                    Button("Upload") {
                        onConfirm(dontShowAgain, prompt.needsFolderChoice ? folder : nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(prompt.needsFolderChoice && UploadPickerCoordinator.validatedFolder(folder) == nil)
                    .accessibilityIdentifier("transfers.preTransferWarning.upload")
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("transfers.preTransferWarning")
    }

    static func summary(for prompt: UploadPrompt) -> String {
        let noun = prompt.count == 1 ? "1 file" : "\(prompt.count) files"
        let size = byteCountFormatted(prompt.totalBytes)
        let place: String
        switch prompt.destination {
        case .folder(let path): place = RemoteNameDisplay.name(path)
        case .homeFallback: place = "the home folder (~)"
        case .needsConfirmation: place = "the folder below"
        }
        return "Uploading \(noun) (\(size) in total) to \(place) on \(prompt.serverName)."
    }

    static func folderNotice(for prompt: UploadPrompt) -> String {
        if case .needsConfirmation(let lastKnown?, let otherHost?) = prompt.destination {
            let machine = otherHost.isEmpty ? "another machine" : RemoteNameDisplay.name(otherHost)
            return "The terminal is in \(RemoteNameDisplay.name(lastKnown)) on \(machine). Files go to \(prompt.serverName), the server this connection was opened to. Enter the folder there."
        }
        if case .needsConfirmation(let lastKnown?, _) = prompt.destination {
            return "Termex can't confirm the current folder. The last one it saw was \(RemoteNameDisplay.name(lastKnown)), but you may have changed directory or reconnected since. Check the folder before uploading."
        }
        return "Termex can't confirm the current folder. Enter the folder to upload to."
    }

    static func byteCountFormatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
