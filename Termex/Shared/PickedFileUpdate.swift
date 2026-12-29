import Dispatch

/// When the text of a picked file goes into its form.
enum PickedFileUpdate {
    typealias Delay = @MainActor (_ update: @escaping @MainActor @Sendable () -> Void) -> Void

    /// Waits until the file picker has gone. An earlier change makes SwiftUI close the form's own sheet too.
    static let afterPickerDismissal: Delay = { update in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { update() } }
    }
}
