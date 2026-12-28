import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DocumentPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onCancel: () -> Void
        private var isFinished = false

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            Log.picker.debug(" didPickDocumentsAt \(urls)")
            finish(with: urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            Log.picker.debug(" cancelled")
            finish(with: nil)
        }

        /// Each picker ends once. Without a file it ends like a cancelled one, or the sheet would stay open.
        private func finish(with url: URL?) {
            guard !isFinished else { return }
            isFinished = true
            if let url { onPick(url) } else { onCancel() }
        }
    }
}

struct DocumentImportSheet: View {
    let title: String
    let contentTypes: [UTType]
    let onPick: @MainActor (URL) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            DocumentPicker(
                contentTypes: contentTypes,
                onPick: { url in
                    onPick(url)
                    dismiss()
                },
                onCancel: {
                    dismiss()
                }
            )
            .ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("documentPicker.sheet")
    }
}
