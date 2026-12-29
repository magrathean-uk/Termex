import Foundation

/// The upload that the terminal's file picker is open for, with the question to tmux about its folder. Only the
/// newest one counts: a late answer for a choice that was replaced or left behind asks the user nothing.
@MainActor
final class TerminalUploadSelection {
    private final class Selection {
        /// Nil without tmux.
        let folder: Task<String?, Never>?

        init(folder: Task<String?, Never>?) {
            self.folder = folder
        }
    }

    private var current: Selection?

    /// The picker opens. `folder` asks tmux while the user picks the files.
    func begin(folder: Task<String?, Never>?) {
        retire()
        current = Selection(folder: folder)
    }

    /// Drops the selection and its question. A result that still arrives for it is ignored.
    func retire() {
        current?.folder?.cancel()
        current = nil
    }

    /// Takes what the picker returned. The engine is taken at once, so the files go to the connection they were
    /// picked for. `destination` is read once tmux has answered. Returns the wait for that answer, if there is one.
    @discardableResult
    func finish(
        _ result: Result<[URL], any Error>,
        engine: () -> (any UploadEnqueuing)?,
        destination: @escaping () -> UploadDestination,
        submit: @escaping ([URL], any UploadEnqueuing, UploadDestination) -> Void,
        fail: (String) -> Void
    ) -> Task<Void, Never>? {
        guard let selection = current else { return nil }
        let urls: [URL]
        do {
            urls = try result.get()
        } catch {
            retire()
            if !Self.isCancellation(error) {
                fail("Upload selection failed: \(error.localizedDescription)")
            }
            return nil
        }
        guard !urls.isEmpty, let engine = engine() else {
            retire()
            return nil
        }
        guard let question = selection.folder else {
            current = nil
            submit(urls, engine, destination())
            return nil
        }
        return Task {
            let folder = await question.value
            guard current === selection else { return }
            current = nil
            submit(urls, engine, destination().insideTmux(paneFolder: folder))
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? CocoaError)?.code == .userCancelled
    }
}
