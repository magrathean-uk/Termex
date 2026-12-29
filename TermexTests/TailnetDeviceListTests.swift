import Foundation
import XCTest
@testable import Termex

@MainActor
final class TailnetDeviceListTests: XCTestCase {
    private struct Refused: LocalizedError {
        var errorDescription: String? { "Refused." }
    }

    @MainActor
    private final class Form {
        var username = "root"
    }

    private let requestA = TailnetImportRequest(tailnet: "a.example", apiToken: "token-a")
    private let requestB = TailnetImportRequest(tailnet: "b.example", apiToken: "token-b")

    func testAnEditDuringTheFetchDropsItsLateAnswer() async throws {
        let answers: [Result<[TailnetDevice], any Error>] = [.success([device("a1")]), .failure(Refused())]
        for (index, late) in answers.enumerated() {
            let client = SuspendedTailnetClient()
            let list = TailnetDeviceList()
            let fetch = start(requestA, on: list, with: client)
            try await client.waitForCount(1)
            XCTAssertTrue(list.isLoading)

            list.sourceChanged(to: TailnetImportRequest(tailnet: "b.example", apiToken: "token-a"))
            XCTAssertTrue(fetch.isCancelled, "\(index)")
            XCTAssertFalse(list.isLoading, "\(index)")

            client.finish(0, with: late)
            await fetch.value
            assertEmpty(list, "\(index)")
        }
    }

    func testAnEditAfterTheFetchDropsTheList() async throws {
        let edits = [
            TailnetImportRequest(tailnet: "b.example", apiToken: "token-a"),
            TailnetImportRequest(tailnet: "a.example", apiToken: "token-b"),
        ]
        for (index, edit) in edits.enumerated() {
            let list = try await fetchedList([device("a1")])
            XCTAssertEqual(list.selectedIDs, ["a1"])

            list.sourceChanged(to: edit)
            assertEmpty(list, "\(index)")
        }
    }

    func testAnEditDropsTheImportResultAndAFailure() async throws {
        let imported = try await fetchedList([device("a1")])
        imported.importSelected(username: "root", savedServers: []) { $0.count }
        XCTAssertNotNil(imported.outcome)
        imported.sourceChanged(to: requestB)
        assertEmpty(imported)

        let failed = TailnetDeviceList()
        await failed.fetch(requestA, load: { throw Refused() }, preselecting: { _ in [] }).value
        XCTAssertEqual(failed.loadError, "Refused.")
        failed.sourceChanged(to: requestB)
        assertEmpty(failed)
    }

    func testSpacesAndTheDefaultTailnetAreNoEdit() async throws {
        let list = TailnetDeviceList()
        let devices = [device("a1")]
        await list.fetch(
            TailnetImportRequest(tailnet: "-", apiToken: "token-a"),
            load: { devices },
            preselecting: { Set($0.map(\.stableID)) }
        ).value

        list.sourceChanged(to: TailnetImportRequest(tailnet: " ", apiToken: " token-a\n"))
        XCTAssertEqual(list.devices, devices)
        XCTAssertEqual(list.selectedIDs, ["a1"])
    }

    func testOnlyTheNewestFetchCountsWhenTwoEndOutOfOrder() async throws {
        let answers: [Result<[TailnetDevice], any Error>] = [.success([device("a1")]), .failure(Refused())]
        for (index, late) in answers.enumerated() {
            for oldEndsFirst in [true, false] {
                let label = "\(index), old first: \(oldEndsFirst)"
                let client = SuspendedTailnetClient()
                let list = TailnetDeviceList()
                let old = start(requestA, on: list, with: client)
                try await client.waitForCount(1)
                let new = start(requestB, on: list, with: client)
                try await client.waitForCount(2)

                if oldEndsFirst {
                    client.finish(0, with: late)
                    await old.value
                    XCTAssertTrue(list.isLoading, label)
                    XCTAssertEqual(list.devices, [], label)
                    XCTAssertNil(list.loadError, label)
                    client.finish(1, with: .success([device("b1")]))
                    await new.value
                } else {
                    client.finish(1, with: .success([device("b1")]))
                    await new.value
                    client.finish(0, with: late)
                    await old.value
                }
                XCTAssertEqual(list.devices.map(\.stableID), ["b1"], label)
                XCTAssertEqual(list.selectedIDs, ["b1"], label)
                XCTAssertNil(list.loadError, label)
                XCTAssertFalse(list.isLoading, label)
            }
        }
    }

    func testRetryReplacesAFailure() async throws {
        let client = SuspendedTailnetClient()
        let list = TailnetDeviceList()
        let failing = start(requestA, on: list, with: client)
        try await client.waitForCount(1)
        client.finish(0, with: .failure(Refused()))
        await failing.value
        XCTAssertEqual(list.loadError, "Refused.")
        XCTAssertFalse(list.isLoading)

        let retry = start(requestA, on: list, with: client)
        XCTAssertNil(list.loadError)
        XCTAssertTrue(list.isLoading)
        try await client.waitForCount(2)
        client.finish(1, with: .success([device("a1")]))
        await retry.value
        XCTAssertEqual(list.selectedIDs, ["a1"])
        XCTAssertNil(list.loadError)
    }

    func testClosingTheFormEndsTheFetch() async throws {
        let client = SuspendedTailnetClient()
        let list = TailnetDeviceList()
        let fetch = start(requestA, on: list, with: client)
        try await client.waitForCount(1)
        list.reset()
        XCTAssertTrue(fetch.isCancelled)
        client.finish(0, with: .success([device("a1")]))
        await fetch.value
        assertEmpty(list)

        // One that had not started yet does no work, such as saving the token.
        var didLoad = false
        let unstarted = list.fetch(requestA, load: { didLoad = true; return [] }, preselecting: { _ in [] })
        list.reset()
        await unstarted.value
        XCTAssertFalse(didLoad)
        assertEmpty(list)
    }

    func testTheSSHUserAtTheEndOfTheFetchDecidesThePreselection() async throws {
        let client = SuspendedTailnetClient()
        let list = TailnetDeviceList()
        let saved = [server(host: "a1.example", user: "root")]
        let form = Form()
        let fetch = list.fetch(requestA) {
            try await client.next()
        } preselecting: { devices in
            let candidates = TailnetServerImportPlanner.candidates(
                from: devices, username: form.username, existingServers: saved
            )
            return Set(candidates.filter { !$0.isDuplicate }.map(\.id))
        }
        try await client.waitForCount(1)
        form.username = "deploy"
        list.sourceChanged(to: requestA)
        XCTAssertFalse(fetch.isCancelled)
        client.finish(0, with: .success([device("a1")]))
        await fetch.value
        XCTAssertEqual(list.selectedIDs, ["a1"])
    }

    func testTheFirstOfARepeatedDeviceIsKept() async throws {
        let list = try await fetchedList([device("a1", host: "first.example"), device("a1", host: "second.example")])
        XCTAssertEqual(list.devices.map(\.name), ["first.example"])
        XCTAssertEqual(list.summaryMessage, "1 devices fetched, 1 ready. 1 repeated entries ignored.")
    }

    func testImportChecksSavedServersAgainAndKeepsWhatFailed() async throws {
        let list = try await fetchedList([device("a1"), device("a2")])
        // Saved by another window after the fetch.
        let saved = [server(host: "a1.example", user: "root")]
        var offered: [String] = []
        list.importSelected(username: "root", savedServers: saved) { candidates in
            offered = candidates.map(\.id)
            throw Refused()
        }
        XCTAssertEqual(offered, ["a2"])
        XCTAssertEqual(list.outcome?.skipped.map(\.id), ["a1"])
        XCTAssertEqual(list.outcome?.failed.map(\.reason), ["Refused."])
        XCTAssertEqual(list.selectedIDs, ["a1", "a2"])

        list.importSelected(username: "root", savedServers: saved) { $0.count }
        XCTAssertEqual(list.outcome?.imported, 1)
        XCTAssertEqual(list.selectedIDs, ["a1"])
    }

    func testDemoModeFillsTheListOffline() async throws {
        // Port 1 refuses every request, so an answer proves that none was sent.
        let client = TailnetAPIClient(baseURL: URL(string: "http://127.0.0.1:1")!, timeout: 1, isDemoMode: true)
        let request = TailnetImportRequest(tailnet: "-", apiToken: "")
        let list = TailnetDeviceList()
        await list.fetch(
            request,
            load: { try await client.devices(for: request) },
            preselecting: { Set($0.map(\.stableID)) }
        ).value
        XCTAssertEqual(list.devices, TailnetDevice.demoDevices)
        XCTAssertEqual(list.selectedIDs.count, TailnetDevice.demoDevices.count)
        XCTAssertNil(list.loadError)
    }

    // MARK: Helpers

    private func device(_ id: String, host: String? = nil) -> TailnetDevice {
        TailnetDevice(id: id, nodeID: id, name: host ?? "\(id).example", authorized: true)
    }

    private func server(host: String, user: String) -> ServerProfile {
        ServerProfile(name: host, hostname: host, port: 22, username: user, authModeRaw: AuthMode.auto.rawValue)
    }

    private func start(
        _ request: TailnetImportRequest,
        on list: TailnetDeviceList,
        with client: SuspendedTailnetClient
    ) -> Task<Void, Never> {
        list.fetch(request, load: { try await client.next() }, preselecting: { Set($0.map(\.stableID)) })
    }

    private func fetchedList(_ devices: [TailnetDevice]) async throws -> TailnetDeviceList {
        let list = TailnetDeviceList()
        await list.fetch(requestA, load: { devices }, preselecting: { Set($0.map(\.stableID)) }).value
        XCTAssertTrue(list.hasFetched)
        return list
    }

    private func assertEmpty(_ list: TailnetDeviceList, _ label: String = "", line: UInt = #line) {
        XCTAssertEqual(list.devices, [], label, line: line)
        XCTAssertEqual(list.selectedIDs, [], label, line: line)
        XCTAssertNil(list.summaryMessage, label, line: line)
        XCTAssertNil(list.loadError, label, line: line)
        XCTAssertNil(list.outcome, label, line: line)
        XCTAssertFalse(list.hasFetched, label, line: line)
        XCTAssertFalse(list.isLoading, label, line: line)
    }
}

/// Answers when the test says so, in any order, and also after the fetch was cancelled.
@MainActor
private final class SuspendedTailnetClient {
    private var waiting: [CheckedContinuation<[TailnetDevice], any Error>] = []

    func next() async throws -> [TailnetDevice] {
        try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    func waitForCount(_ count: Int) async throws {
        for _ in 0..<500 where waiting.count < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(waiting.count, count)
    }

    func finish(_ index: Int, with result: Result<[TailnetDevice], any Error>) {
        waiting[index].resume(with: result)
    }
}
