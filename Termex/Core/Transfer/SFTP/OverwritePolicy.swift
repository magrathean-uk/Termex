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
        /// Cancel, for every conflict of the batch.
        case skipAll
    }

    /// Gets the path, the size of the batch, and whether Overwrite can replace
    /// the file; see `resolve`.
    var uiPresenter: (String, Int, Bool) async -> UIDecision = { _, _, _ in .cancel }

    private struct StickyDecision {
        let decision: Decision
        /// The number of the question that it answered.
        let question: Int
        /// False when that question said that the existing file stays.
        let canReplace: Bool
    }

    /// "Apply to all" choices by batch, so that queuing another batch does not
    /// clear the choice of one that still runs.
    private var stickyDecisions: [UUID: StickyDecision] = [:]

    /// How many questions the user was asked so far.
    private(set) var questionCount = 0

    /// `reusesStickyRename` is false when the file found at `path` can be the
    /// transfer's own work: renaming without asking would make a second copy.
    /// `questionsBeforeRetry` is `questionCount` at the time the user pressed
    /// Retry. No choice from before it counts, so that Retry asks again, but
    /// one that the user makes for the whole batch afterwards does.
    /// `canReplace` is false when the server cannot check the download, so that
    /// Overwrite would keep the existing file as well. Overwrite for all that
    /// was chosen on that promise is no consent to replace another file.
    func resolve(
        path: String,
        batchID: UUID,
        batchSize: Int,
        reusesStickyRename: Bool = true,
        questionsBeforeRetry: Int = 0,
        canReplace: Bool = true
    ) async -> Decision {
        if let sticky = stickyDecisions[batchID],
           sticky.question > questionsBeforeRetry,
           reusesStickyRename || sticky.decision != .rename,
           sticky.canReplace || !canReplace || sticky.decision != .overwrite {
            return sticky.decision
        }

        questionCount += 1
        let question = questionCount
        func remember(_ decision: Decision) {
            guard batchSize > 1 else { return }
            stickyDecisions[batchID] = StickyDecision(decision: decision, question: question, canReplace: canReplace)
        }
        let uiDecision = await uiPresenter(path, batchSize, canReplace)
        // An answer that crossed the cancellation of its transfer must not
        // count for the rest of the batch.
        guard !Task.isCancelled else { return .cancel }
        switch uiDecision {
        case .overwrite(let applyToAll):
            if applyToAll { remember(.overwrite) }
            return .overwrite
        case .rename(let applyToAll):
            if applyToAll { remember(.rename) }
            return .rename
        case .cancel:
            return .cancel
        case .skipAll:
            remember(.cancel)
            return .cancel
        }
    }
}
