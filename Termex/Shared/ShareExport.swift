import Foundation
import Observation

/// The one file that a screen hands to the share sheet. An export that is prepared in the background gets this
/// place only while it is still wanted. A result that comes too late is deleted and never replaces another file.
@MainActor @Observable
final class ShareExport {
    /// The file that the share sheet shows.
    private(set) var url: URL?
    private(set) var isPreparing = false
    @ObservationIgnored private var preparation: (id: UUID, task: Task<Void, Never>)?

    /// Shares a file that is ready. An export that is still being prepared is given up for it.
    func share(_ file: URL) {
        cancelPreparation()
        if let url, url != file { Self.delete(url) }
        url = file
    }

    func prepare(
        _ build: @escaping @MainActor () async throws -> URL,
        onFailure: @escaping @MainActor (any Error) -> Void
    ) {
        guard !isPreparing, url == nil else { return }
        isPreparing = true
        let id = UUID()
        let task = Task { [weak self] in
            let result: Result<URL, any Error>
            do {
                result = .success(try await build())
            } catch {
                result = .failure(error)
            }
            guard let self, self.preparation?.id == id else {
                if case .success(let late) = result { Self.delete(late) }
                return
            }
            self.preparation = nil
            self.isPreparing = false
            switch result {
            case .success(let file): self.url = file
            case .failure(let error): onFailure(error)
            }
        }
        preparation = (id, task)
    }

    /// For a screen that goes away. A file that is being shared already stays until its sheet has closed.
    func cancelPreparation() {
        preparation?.task.cancel()
        preparation = nil
        isPreparing = false
    }

    /// Call when the share sheet has closed.
    func finishSharing() {
        if let url { Self.delete(url) }
        url = nil
    }

    private static func delete(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
    }
}
