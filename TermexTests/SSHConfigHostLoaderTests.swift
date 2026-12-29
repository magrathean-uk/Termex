import ConfigKit
import Foundation
import XCTest
@testable import Termex

@MainActor
final class SSHConfigHostLoaderTests: XCTestCase {
    func testOnlyTheNewestReadIsShown() async throws {
        struct Unreadable: Error {}
        let old: [Result<[ResolvedHostConfig], any Error>] = [
            .success([host("old")]), .failure(ConfigStoreError.missingBookmark), .failure(Unreadable()),
        ]
        for (index, late) in old.enumerated() {
            let reads = SuspendedReads()
            let loader = SSHConfigHostLoader { try await reads.next() }
            loader.refresh()
            try await reads.waitForCount(1)
            loader.refresh()
            try await reads.waitForCount(2)

            reads.finish(1, with: .success([host("new")]))
            try await waitUntil { loader.hosts.map(\.hostAlias) == ["new"] }
            reads.finish(0, with: late)
            await settle()
            XCTAssertEqual(loader.hosts.map(\.hostAlias), ["new"], "\(index)")
            XCTAssertNil(loader.errorMessage, "\(index)")
        }
    }

    func testOldRowsDoNotAppearBeforeTheNewestReadEnds() async throws {
        let reads = SuspendedReads()
        let loader = SSHConfigHostLoader { try await reads.next() }
        loader.refresh()
        try await reads.waitForCount(1)
        loader.refresh()
        try await reads.waitForCount(2)

        reads.finish(0, with: .success([host("old")]))
        await settle()
        XCTAssertEqual(loader.hosts, [])
        reads.finish(1, with: .failure(ConfigStoreError.configFileMissing))
        try await waitUntil { loader.errorMessage != nil }
        XCTAssertEqual(loader.errorMessage, UserFacingMessage.config(ConfigStoreError.configFileMissing))

        // A retry keeps the message until it ends, and then shows its rows.
        loader.refresh()
        try await reads.waitForCount(3)
        XCTAssertNotNil(loader.errorMessage)
        reads.finish(2, with: .success([host("again")]))
        try await waitUntil { loader.errorMessage == nil }
        XCTAssertEqual(loader.hosts.map(\.hostAlias), ["again"])

        // A config that was cleared elsewhere empties the list and is no error.
        loader.refresh()
        try await reads.waitForCount(4)
        reads.finish(3, with: .failure(ConfigStoreError.missingBookmark))
        try await waitUntil { loader.hosts.isEmpty }
        XCTAssertNil(loader.errorMessage)
    }

    func testAReadDoesNotKeepAClosedFormAlive() async throws {
        let reads = SuspendedReads()
        var loader: SSHConfigHostLoader? = SSHConfigHostLoader { try await reads.next() }
        weak let closed = loader
        loader?.refresh()
        try await reads.waitForCount(1)
        loader = nil
        XCTAssertNil(closed)
        reads.finish(0, with: .success([host("late")]))
        await settle()
    }

    func testCommittedOverviewReplacesAnInFlightRefreshWithoutAnotherRead() async throws {
        let reads = SuspendedReads()
        let loader = SSHConfigHostLoader { try await reads.next() }
        loader.refresh()
        try await reads.waitForCount(1)

        let committed = host("committed")
        loader.presentCommitted(SSHConfigOverview(hosts: [committed], notices: []))
        XCTAssertEqual(loader.hosts, [committed])
        reads.finish(0, with: .failure(ConfigStoreError.configFileMissing))
        await settle()
        XCTAssertEqual(loader.hosts, [committed])
        XCTAssertNil(loader.errorMessage)
        try await reads.waitForCount(1)
    }

    // MARK: Helpers

    private func host(_ alias: String) -> ResolvedHostConfig {
        ResolvedHostConfig(hostAlias: alias, hostName: "\(alias).example")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    /// Long enough for a read that has just ended to reach the main actor.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(100))
    }
}

/// Reads of the config that end when the test says so, in any order.
private final class SuspendedReads: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<[ResolvedHostConfig], any Error>] = []

    func next() async throws -> [ResolvedHostConfig] {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting.append(continuation) }
        }
    }

    func waitForCount(_ count: Int) async throws {
        for _ in 0..<500 where lock.withLock({ waiting.count }) < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(lock.withLock { waiting.count }, count)
    }

    func finish(_ index: Int, with result: Result<[ResolvedHostConfig], any Error>) {
        lock.withLock { waiting[index] }.resume(with: result)
    }
}
