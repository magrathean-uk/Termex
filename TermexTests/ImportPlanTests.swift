import Foundation
import XCTest
@testable import Termex

final class ImportPlanTests: XCTestCase {
    private struct Item: Equatable {
        var id: UUID
        var label: String
        var secrets = 0
    }

    private let first = UUID()
    private let second = UUID()
    private let third = UUID()

    func testInterleavedDuplicatesKeepTheirOrderAndTheCopyWithMostSecrets() {
        var plan = ImportPlan()

        let kept = plan.uniqueIncoming([
            Item(id: first, label: "a"), Item(id: second, label: "b", secrets: 1), Item(id: first, label: "c", secrets: 3),
            Item(id: third, label: "d"), Item(id: second, label: "e", secrets: 1), Item(id: first, label: "f", secrets: 3)
        ], kind: .server, id: \.id, secretCount: \.secrets)

        XCTAssertEqual(kept.map(\.label), ["c", "b", "d"])
        XCTAssertEqual(plan.duplicates, [
            ImportPlan.Duplicate(kind: .server, id: first, source: .incoming, count: 3),
            ImportPlan.Duplicate(kind: .server, id: second, source: .incoming, count: 2)
        ])
    }

    /// Comparing every pair would take 800 million comparisons, and far longer than this limit.
    func testManyCopiesOfOneItemAreNotComparedInPairs() {
        let items = (0..<40_000).map { Item(id: first, label: "\($0)") }
        var plan = ImportPlan()
        let started = Date()

        let kept = plan.uniqueIncoming(items, kind: .snippet, id: \.id)

        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(kept.map(\.label), ["0"])
        XCTAssertEqual(plan.duplicates.map(\.count), [40_000])
    }
}
