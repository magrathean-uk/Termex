import QuickLook
import SwiftUI
import UIKit

/// What a person can do with a finished download: look at it, share it, copy it to Files or delete it.
struct DownloadedFileActions: View {
    let url: URL
    /// Called after the file was deleted, so that its row can go as well.
    let onDeleted: () -> Void

    @State private var previewURL: URL?
    @State private var showingExporter = false
    @State private var confirmingDelete = false
    @State private var deletionError: String?

    var body: some View {
        HStack(spacing: 20) {
            Spacer(minLength: 8)
            // Quick Look can't show a folder.
            if !isFolder {
                Button("Quick Look", systemImage: "eye") { previewURL = url }
                    .accessibilityIdentifier("transfers.quickLook")
            }
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("transfers.share")
            Button("Save to Files", systemImage: "folder.badge.plus") { showingExporter = true }
                .accessibilityIdentifier("transfers.saveToFiles")
            Button("Delete Download", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                .accessibilityIdentifier("transfers.deleteDownload")
        }
        .labelStyle(.iconOnly)
        // Otherwise a tap anywhere in the list row triggers every button.
        .buttonStyle(.borderless)
        .quickLookPreview($previewURL)
        .sheet(isPresented: $showingExporter) {
            FileCopyPicker(url: url) { showingExporter = false }
                .ignoresSafeArea()
        }
        .confirmationDialog("Delete this download?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Download", role: .destructive) { deleteFile() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(RemoteNameDisplay.name(url.lastPathComponent)) will be deleted from this device. The file on the server stays.")
        }
        .alert("Could Not Delete Download", isPresented: Binding(
            get: { deletionError != nil },
            set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(RemoteNameDisplay.message(deletionError ?? ""))
        }
    }

    private var isFolder: Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func deleteFile() {
        do {
            try FileManager.default.removeItem(at: url)
            onDeleted()
        } catch {
            deletionError = error.localizedDescription
        }
    }
}

/// The system picker that copies a file or a folder to a place the user chooses.
private struct FileCopyPicker: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish()
        }
    }
}
