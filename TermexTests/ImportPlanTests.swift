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

    /// Without `sameItem` the copies are grouped directly. The result must be the one that comparing every pair gives.
    func testDirectGroupingPlansWhatComparingEveryPairPlans() {
        let cases: [(name: String, items: [Item])] = [
            ("nothing", []),
            ("no duplicates", [Item(id: first, label: "a"), Item(id: second, label: "b")]),
            ("a tie", [Item(id: first, label: "a", secrets: 1), Item(id: first, label: "b", secrets: 1)]),
            ("the later one has more secrets", [
                Item(id: first, label: "a", secrets: 1), Item(id: first, label: "b", secrets: 2),
                Item(id: first, label: "c", secrets: 2)
            ]),
            ("interleaved", [
                Item(id: first, label: "a"), Item(id: second, label: "b", secrets: 1), Item(id: first, label: "c", secrets: 3),
                Item(id: third, label: "d"), Item(id: second, label: "e", secrets: 1), Item(id: first, label: "f", secrets: 3)
            ])
        ]
        for (name, items) in cases {
            var direct = ImportPlan()
            var compared = ImportPlan()

            let directItems = direct.uniqueIncoming(items, kind: .server, id: \.id, secretCount: \.secrets)
            let comparedItems = compared.uniqueIncoming(
                items, kind: .server, id: \.id, secretCount: \.secrets, sameItem: { _, _ in true }
            )

            XCTAssertEqual(directItems, comparedItems, name)
            XCTAssertEqual(direct, compared, name)
        }
    }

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

    /// Keys still go through their own comparison.
    func testDifferentItemsUnderOneIdentifierAreToldApart() {
        var plan = ImportPlan()

        let kept = plan.uniqueIncoming(
            [Item(id: first, label: "a"), Item(id: first, label: "b", secrets: 1), Item(id: first, label: "a", secrets: 2)],
            kind: .key, id: \.id, secretCount: \.secrets,
            sameItem: { $0.label == $1.label },
            describe: { ImportPlan.SkippedCopy(label: $0.label, fingerprint: nil) }
        )

        XCTAssertEqual(kept, [Item(id: first, label: "a", secrets: 2)])
        XCTAssertEqual(plan.duplicates.first?.source, .differentKey)
        XCTAssertEqual(plan.duplicates.first?.skipped.map(\.label), ["b"])
    }
}
