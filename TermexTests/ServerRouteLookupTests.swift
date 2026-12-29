import Foundation
import XCTest
@testable import Termex

@MainActor
final class ServerRouteLookupTests: XCTestCase {
    /// Stands in for the store: returns the record from the given fetch on, or never.
    private final class Store {
        var fetchCount = 0
        private let arrivesAtFetch: Int?

        init(arrivesAtFetch: Int? = nil) { self.arrivesAtFetch = arrivesAtFetch }

        func fetch() -> String? {
            fetchCount += 1
            guard let arrivesAtFetch, fetchCount >= arrivesAtFetch else { return nil }
            return "server"
        }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { await Task.yield() }
    }

    func testARecordIsFoundAtOnceOrWhenItArrives() async {
        for fetch in [1, 3, 20] {
            let store = Store(arrivesAtFetch: fetch)
            guard case let .found(record, attempt) = await ServerRouteLookup.run(delay: .milliseconds(1), fetch: store.fetch) else {
                return XCTFail("not found at fetch \(fetch)")
            }
            XCTAssertEqual(record, "server")
            XCTAssertEqual(attempt, fetch - 1)
            XCTAssertEqual(store.fetchCount, fetch)
        }
    }

    func testAMissingRecordEndsTheLookupAfterEveryAttempt() async {
        let store = Store()
        guard case .notFound = await ServerRouteLookup.run(delay: .milliseconds(1), fetch: store.fetch) else {
            return XCTFail("a missing server must be reported")
        }
        XCTAssertEqual(store.fetchCount, 20)
    }

    func testLeavingTheRouteStopsTheLookupDuringItsWait() async {
        let store = Store(arrivesAtFetch: 2)
        let lookup = Task { await ServerRouteLookup.run(delay: .seconds(60), fetch: store.fetch) }
        await waitUntil { store.fetchCount == 1 }
        lookup.cancel()
        guard case .cancelled = await lookup.value else { return XCTFail("a route that has gone got a result") }
        XCTAssertEqual(store.fetchCount, 1)
    }

    func testAnotherRouteLooksUpItsOwnServer() async {
        let first = Store(arrivesAtFetch: 2)
        let old = Task { await ServerRouteLookup.run(delay: .seconds(60), fetch: first.fetch) }
        await waitUntil { first.fetchCount == 1 }
        old.cancel()
        let second = Store(arrivesAtFetch: 2)
        guard case .found = await ServerRouteLookup.run(delay: .milliseconds(1), fetch: second.fetch) else {
            return XCTFail("the new route found nothing")
        }
        guard case .cancelled = await old.value else { return XCTFail("the old route got a result") }
        XCTAssertEqual(first.fetchCount, 1)
    }

    func testARouteThatWasCancelledBeforeItStartedReadsNothing() async {
        let store = Store(arrivesAtFetch: 1)
        let lookup = Task { await ServerRouteLookup.run(fetch: store.fetch) }
        lookup.cancel()
        guard case .cancelled = await lookup.value else { return XCTFail("a route that has gone got a result") }
        XCTAssertEqual(store.fetchCount, 0)
    }
}
