import Foundation
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class SnippetInsertionTests: XCTestCase {
    private struct FetchFailure: Error {}
    private struct SaveFailure: Error {}

    func testAFailedOrderLookupStoresNothingAndARetryGoesToTheEnd() throws {
        let context = try makeContext([("First", 0), ("Second", 1)])

        XCTAssertThrowsError(try SnippetInsertion.add(
            Snippet(name: "New", command: "uptime"), in: context, fetch: { _ in throw FetchFailure() }
        )) { XCTAssertTrue($0 is FetchFailure) }
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try stored(context), [Row("First", 0), Row("Second", 1)])

        try SnippetInsertion.add(Snippet(name: "New", command: "uptime"), in: context)
        XCTAssertEqual(try stored(context), [Row("First", 0), Row("Second", 1), Row("New", 2)])
    }

    func testAFailedOrderLookupStoresNoCopyAndARetryWorks() throws {
        let context = try makeContext([("First", 0), ("Last", .max)])
        let last = try snippet("Last", in: context)

        XCTAssertThrowsError(try SnippetInsertion.duplicate(
            last, in: context, fetch: { _ in throw FetchFailure() }
        )) { XCTAssertTrue($0 is FetchFailure) }
        XCTAssertEqual(try stored(context), [Row("First", 0), Row("Last", .max)])

        try SnippetInsertion.duplicate(last, in: context)
        XCTAssertEqual(try stored(context), [Row("First", 0), Row("Last", 1), Row("Last Copy", 2)])
    }

    func testAddAfterTheHighestValueKeepsTheOrderAndTheOlderValues() throws {
        let context = try makeContext(exhausted)

        try SnippetInsertion.add(Snippet(name: "New", command: "uptime"), in: context)

        XCTAssertEqual(try stored(context), closed + [Row("New", 4)])
    }

    func testDuplicateOfTheHighestValueKeepsTheOrderAndTheOlderValues() throws {
        let context = try makeContext(exhausted)

        try SnippetInsertion.duplicate(try snippet("Last older", in: context), in: context)

        XCTAssertEqual(try stored(context), closed + [Row("Last older Copy", 4)])
    }

    func testOneBelowTheHighestValueNeedsNoNewNumbers() throws {
        let added = try makeContext([("First", 7), ("Last", .max - 1)])
        try SnippetInsertion.add(Snippet(name: "New", command: "uptime"), in: added)
        XCTAssertEqual(try stored(added), [Row("First", 7), Row("Last", .max - 1), Row("New", .max)])

        let copied = try makeContext([("First", 7), ("Last", .max - 1)])
        try SnippetInsertion.duplicate(try snippet("Last", in: copied), in: copied)
        XCTAssertEqual(try stored(copied), [Row("First", 7), Row("Last", .max - 1), Row("Last Copy", .max)])
    }

    func testAFailedSaveTakesTheNewNumbersBack() throws {
        let context = try makeContext(exhausted)
        let before = try stored(context)

        XCTAssertThrowsError(try SnippetInsertion.add(
            Snippet(name: "New", command: "uptime"), in: context, save: { _ in throw SaveFailure() }
        )) { XCTAssertTrue($0 is SaveFailure) }
        XCTAssertFalse(context.hasChanges)
        XCTAssertThrowsError(try SnippetInsertion.duplicate(
            try snippet("Last older", in: context), in: context, save: { _ in throw SaveFailure() }
        )) { XCTAssertTrue($0 is SaveFailure) }
        XCTAssertFalse(context.hasChanges)

        // A later save must not store what the failed ones left behind.
        try context.save()
        XCTAssertEqual(try stored(context), before)

        try SnippetInsertion.add(Snippet(name: "New", command: "uptime"), in: context)
        XCTAssertEqual(try stored(context), closed + [Row("New", 4)])
    }

    func testAMissingValueCountsAsZeroAndUnsavedSnippetsCount() throws {
        let context = try makeContext([("Missing", nil), ("Negative", -4)])
        try SnippetInsertion.add(Snippet(name: "New", command: "uptime"), in: context)
        XCTAssertEqual(try stored(context), [Row("Missing", nil), Row("Negative", -4), Row("New", 1)])

        context.insert(Snippet(name: "Unsaved", command: "date", sortOrder: 8))
        try SnippetInsertion.add(Snippet(name: "Newest", command: "uptime"), in: context)
        XCTAssertEqual(try stored(context).suffix(2), [Row("Unsaved", 8), Row("Newest", 9)])
    }

    func testTheFirstSnippetGetsZero() throws {
        let context = try makeContext([])
        try SnippetInsertion.add(Snippet(name: "New", command: "uptime"), in: context)
        XCTAssertEqual(try stored(context), [Row("New", 0)])
    }

    // MARK: - Helpers

    private struct Row: Equatable {
        let name: String
        let order: Int?

        init(_ name: String, _ order: Int?) {
            self.name = name
            self.order = order
        }
    }

    /// Oldest first, as `makeContext` dates them.
    private let exhausted: [(String, Int?)] = [
        ("Missing", nil), ("Negative", -4), ("Zero", 0), ("Tied older", 3), ("Tied newer", 3),
        ("Later", 90), ("Last older", .max), ("Last newer", .max),
    ]

    /// The list order of `exhausted` once there is room after the last value.
    private let closed = [
        Row("Missing", nil), Row("Negative", -4), Row("Zero", 0), Row("Tied newer", 1), Row("Tied older", 1),
        Row("Later", 2), Row("Last newer", 3), Row("Last older", 3),
    ]

    private func makeContext(_ rows: [(String, Int?)]) throws -> ModelContext {
        let schema = Schema([Snippet.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        for (index, row) in rows.enumerated() {
            let snippet = Snippet(
                name: row.0, command: "echo \(index)", createdAt: Date(timeIntervalSince1970: Double(index))
            )
            snippet.sortOrderValue = row.1
            context.insert(snippet)
        }
        try context.save()
        return context
    }

    private func snippet(_ name: String, in context: ModelContext) throws -> Snippet {
        try XCTUnwrap(context.fetch(FetchDescriptor<Snippet>()).first { $0.name == name })
    }

    /// What a new context reads, sorted like the snippet list.
    private func stored(_ context: ModelContext) throws -> [Row] {
        try ModelContext(context.container).fetch(FetchDescriptor<Snippet>(
            sortBy: [SortDescriptor(\.sortOrderValue), SortDescriptor(\.createdAt, order: .reverse)]
        )).map { Row($0.name, $0.sortOrderValue) }
    }
}
