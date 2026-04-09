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

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            Log.picker.debug(" didPickDocumentsAt \(urls)")
            if let url = urls.first {
                onPick(url)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            Log.picker.debug(" cancelled")
            onCancel()
        }
    }
}

// Helper to present document picker from UIKit
@MainActor
class DocumentPickerPresenter {
    static func present(from view: UIView, contentTypes: [UTType], onPick: @escaping @MainActor (URL) -> Void) {
        guard let viewController = view.findViewController() else {
            Log.picker.debug(" Could not find view controller")
            return
        }

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes)
        let delegate = PickerDelegate(onPick: onPick)
        objc_setAssociatedObject(picker, "delegate", delegate, .OBJC_ASSOCIATION_RETAIN)
        picker.delegate = delegate
        picker.allowsMultipleSelection = false

        Log.picker.debug(" Presenting picker")
        viewController.present(picker, animated: true)
    }

    private class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        let onPick: @MainActor (URL) -> Void

        init(onPick: @escaping @MainActor (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            Log.picker.debug(" didPickDocumentsAt \(urls)")
            if let url = urls.first {
                Task { @MainActor in
                    self.onPick(url)
                }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            Log.picker.debug(" cancelled")
        }
    }
}

extension UIView {
    func findViewController() -> UIViewController? {
        if let nextResponder = self.next as? UIViewController {
            return nextResponder
        } else if let nextResponder = self.next as? UIView {
            return nextResponder.findViewController()
        } else {
            return nil
        }
    }
}

struct DocumentPickerButton: UIViewRepresentable {
    let contentTypes: [UTType]
    let onPick: @MainActor (URL) -> Void
    @Binding var shouldPresent: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if shouldPresent {
            Task { @MainActor in
                shouldPresent = false
                DocumentPickerPresenter.present(from: uiView, contentTypes: contentTypes, onPick: onPick)
            }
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
