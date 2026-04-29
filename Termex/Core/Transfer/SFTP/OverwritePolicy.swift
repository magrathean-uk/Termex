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

    private var stickyBatchID: UUID?
    private var stickyDecision: Decision?

    func beginBatch(_ batchID: UUID) {
        if stickyBatchID != batchID {
            stickyBatchID = nil
            stickyDecision = nil
        }
    }

    func resolve(path: String, batchID: UUID, batchSize: Int) async -> Decision {
        if stickyBatchID == batchID, let stickyDecision {
            return stickyDecision
        }

        let uiDecision = await uiPresenter(path, batchSize)
        switch uiDecision {
        case .overwrite(let applyToAll):
            if applyToAll, batchSize > 1 {
                stickyBatchID = batchID
                stickyDecision = .overwrite
            }
            return .overwrite
        case .rename(let applyToAll):
            if applyToAll, batchSize > 1 {
                stickyBatchID = batchID
                stickyDecision = .rename
            }
            return .rename
        case .cancel:
            return .cancel
        }
    }
}
