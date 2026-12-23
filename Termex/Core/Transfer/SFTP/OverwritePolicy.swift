import Foundation

@MainActor
final class OverwritePolicy {
    enum Decision: Equatable {
        case overwrite
        case rename
        case cancel
    }

    enum UIDecision: Equatable {
        case overwrite(applyToAll: Bool)
        case rename(applyToAll: Bool)
        case cancel
    }

    /// Gets the path, the size of the batch, and whether Overwrite can replace
    /// the file; see `resolve`.
    var uiPresenter: (String, Int, Bool) async -> UIDecision = { _, _, _ in .cancel }

    /// "Apply to all" choices by batch, so that queuing another batch does not
    /// clear the choice of one that still runs.
    private var stickyDecisions: [UUID: Decision] = [:]

    /// `reusesStickyRename` is false when the file found at `path` can be the
    /// transfer's own work: renaming without asking would make a second copy.
    /// `canReplace` is false when the server cannot check the download, so that
    /// Overwrite would keep the existing file as well.
    func resolve(
        path: String,
        batchID: UUID,
        batchSize: Int,
        reusesStickyRename: Bool = true,
        canReplace: Bool = true
    ) async -> Decision {
        if let sticky = stickyDecisions[batchID], reusesStickyRename || sticky != .rename {
            return sticky
        }

        let uiDecision = await uiPresenter(path, batchSize, canReplace)
        switch uiDecision {
        case .overwrite(let applyToAll):
            if applyToAll, batchSize > 1 {
                stickyDecisions[batchID] = .overwrite
            }
            return .overwrite
        case .rename(let applyToAll):
            if applyToAll, batchSize > 1 {
                stickyDecisions[batchID] = .rename
            }
            return .rename
        case .cancel:
            return .cancel
        }
    }
}
