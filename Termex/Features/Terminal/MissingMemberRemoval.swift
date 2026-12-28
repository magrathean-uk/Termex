import Foundation
import SwiftData

/// Takes an unavailable server out of a named workplace and out of the window that shows it.
@MainActor
enum MissingMemberRemoval {
    /// The saved record, or nil when the workplace no longer exists. A failed read throws, so that it is
    /// never mistaken for a deleted workplace.
    static func savedWorkplace(_ id: UUID, in context: ModelContext) throws -> Workplace? {
        try context.fetch(FetchDescriptor<Workplace>(predicate: #Predicate { $0.id == id })).first
    }

    /// The pane goes only after the saved workplace has been read and changed. If this throws, the panes and
    /// the membership are as before, and other unsaved edits in `context` are still there.
    /// `fetch` and `save` are injectable so tests can force a failure.
    static func remove(
        _ id: UUID,
        workplaceID: UUID?,
        paneIDs: inout [UUID],
        temporaryPaneIDs: inout [UUID],
        context: ModelContext,
        fetch: (UUID, ModelContext) throws -> Workplace? = { try savedWorkplace($0, in: $1) },
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        if let workplaceID, let workplace = try fetch(workplaceID, context), workplace.serverIDs.contains(id) {
            let previous = workplace.serverIDsData
            workplace.serverIDs = WorkplaceMembers.removing(id, from: workplace.serverIDs)
            do {
                try save(context)
            } catch {
                // Otherwise a later save of something else would remove the member after all. A rollback would
                // also drop the unsaved edits of other records.
                workplace.serverIDsData = previous
                throw error
            }
        }
        temporaryPaneIDs.removeAll { $0 == id }
        paneIDs = WorkplaceMembers.removing(id, from: paneIDs)
    }
}
