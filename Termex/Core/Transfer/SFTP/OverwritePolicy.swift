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

    var uiPresenter: (String, Int) async -> UIDecision = { _, _ in .cancel }

    /// "Apply to all" choices by batch, so that queuing another batch does not
    /// clear the choice of one that still runs.
    private var stickyDecisions: [UUID: Decision] = [:]

    /// `reusesStickyRename` is false when the file found at `path` can be the
    /// transfer's own work: renaming without asking would make a second copy.
    func resolve(
        path: String,
        batchID: UUID,
        batchSize: Int,
        reusesStickyRename: Bool = true
    ) async -> Decision {
        if let sticky = stickyDecisions[batchID], reusesStickyRename || sticky != .rename {
            return sticky
        }

        let uiDecision = await uiPresenter(path, batchSize)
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
