import SwiftData
import XCTest
@testable import Termex

@MainActor
final class MissingMemberRemovalTests: XCTestCase {
    private struct Forced: Error {}

    private let a = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let missing = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    private let c = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000003")!
    private let temporary = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000004")!
    private let workplaceID = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000001")!

    private var container: ModelContainer!
    private var context: ModelContext!
    private var paneIDs: [UUID] = []
    private var temporaryPaneIDs: [UUID] = []

    override func setUp() async throws {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self,
        ])
        container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        context = ModelContext(container)
        let workplace = Workplace(id: workplaceID, name: "Work")
        workplace.serverIDs = [a, missing, c]
        context.insert(workplace)
        context.insert(Snippet(name: "Before", command: "uptime"))
        try context.save()
        // This window shows the members in its own order, with one session that only it has.
        paneIDs = [c, missing, temporary, a]
        temporaryPaneIDs = [temporary]
    }

    override func tearDown() async throws {
        context = nil
        container = nil
    }

    func testFailedSaveKeepsTheMemberAfterAnUnrelatedSave() throws {
        try editSnippet("Pending")
        XCTAssertThrowsError(try remove(save: { _ in throw Forced() }))
        try assertNothingRemoved()
        XCTAssertEqual(try snippetName(in: context), "Pending", "The unrelated unsaved edit was lost")

        try context.save()
        try assertNothingRemoved()
        XCTAssertEqual(try snippetName(in: ModelContext(container)), "Pending")

        try remove()
        try assertOnlyMissingRemoved()
    }

    func testFailedFetchIsNotTakenForADeletedWorkplace() throws {
        XCTAssertThrowsError(try remove(fetch: { _, _ in throw Forced() }))
        try editSnippet("After")
        try context.save()
        try assertNothingRemoved()

        try remove()
        try assertOnlyMissingRemoved()
    }

    func testDeletedWorkplaceStillLetsThePaneGo() throws {
        context.delete(try XCTUnwrap(MissingMemberRemoval.savedWorkplace(workplaceID, in: context)))
        try context.save()
        try remove()
        XCTAssertEqual(paneIDs, [c, temporary, a])
    }

    func testMissingTemporaryPaneLeavesTheSavedWorkplaceAlone() throws {
        try remove(temporary, save: { _ in XCTFail("Nothing in the workplace changed") })
        XCTAssertEqual(paneIDs, [c, missing, a])
        XCTAssertEqual(temporaryPaneIDs, [])
        XCTAssertEqual(try savedMembers(), [a, missing, c])
    }

    // MARK: - Helpers

    private func remove(
        _ id: UUID? = nil,
        fetch: (UUID, ModelContext) throws -> Workplace? = { try MissingMemberRemoval.savedWorkplace($0, in: $1) },
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        try MissingMemberRemoval.remove(
            id ?? missing,
            workplaceID: workplaceID,
            paneIDs: &paneIDs,
            temporaryPaneIDs: &temporaryPaneIDs,
            context: context,
            fetch: fetch,
            save: save
        )
    }

    private func assertNothingRemoved(line: UInt = #line) throws {
        XCTAssertEqual(paneIDs, [c, missing, temporary, a], line: line)
        XCTAssertEqual(temporaryPaneIDs, [temporary], line: line)
        XCTAssertEqual(try savedMembers(), [a, missing, c], line: line)
        try assertRestores([c, missing, temporary, a], focus: missing, line: line)
    }

    private func assertOnlyMissingRemoved(line: UInt = #line) throws {
        XCTAssertEqual(paneIDs, [c, temporary, a], line: line)
        XCTAssertEqual(temporaryPaneIDs, [temporary], line: line)
        XCTAssertEqual(try savedMembers(), [a, c], line: line)
        try assertRestores([c, temporary, a], focus: nil, line: line)
        try assertRestores([c, temporary, a], focus: a, line: line)
    }

    /// Saves the route as the window does and restores it against the reloaded workplace, as a launch does.
    /// `focus` is what must be left of a focus on that pane, or on the removed one when nil.
    private func assertRestores(_ expected: [UUID], focus: UUID?, line: UInt) throws {
        let route = PersistedRootRoute.workplace(
            workplaceID,
            serverIDs: paneIDs,
            focusedPaneID: WorkplaceMembers.retainedFocus(focus ?? missing, members: paneIDs),
            temporaryServerIDs: temporaryPaneIDs
        )
        let saved = try JSONDecoder().decode(PersistedRootRoute.self, from: JSONEncoder().encode(route))
        let members = WorkplaceMembers.merged(
            savedRouteIDs: saved.serverIDs,
            workplaceIDs: try savedMembers(),
            temporaryIDs: saved.temporaryServerIDs,
            closedIDs: saved.closedServerIDs
        )
        XCTAssertEqual(members, expected, line: line)
        XCTAssertEqual(WorkplaceMembers.retainedFocus(saved.focusedPaneID, members: members), focus, line: line)
    }

    /// The members in the store, read by a context that has no unsaved changes.
    private func savedMembers() throws -> [UUID] {
        try XCTUnwrap(MissingMemberRemoval.savedWorkplace(workplaceID, in: ModelContext(container))).serverIDs
    }

    private func editSnippet(_ name: String) throws {
        try XCTUnwrap(context.fetch(FetchDescriptor<Snippet>()).first).name = name
    }

    private func snippetName(in context: ModelContext) throws -> String? {
        try context.fetch(FetchDescriptor<Snippet>()).first?.name
    }
}
