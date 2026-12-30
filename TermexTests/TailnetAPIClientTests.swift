import Foundation
import XCTest
@testable import Termex

final class TailnetAPIClientTests: XCTestCase {
    func testTailnetNameIsEncodedOnce() throws {
        let client = TailnetAPIClient(baseURL: URL(string: "https://api.example.com/api/v2")!, isDemoMode: false)

        XCTAssertEqual(
            client.devicesURL(tailnet: "name@example.com")?.absoluteString,
            "https://api.example.com/api/v2/tailnet/name%40example.com/devices?fields=default"
        )
        XCTAssertEqual(
            client.devicesURL(tailnet: "a/b")?.absoluteString,
            "https://api.example.com/api/v2/tailnet/a%2Fb/devices?fields=default"
        )
        XCTAssertEqual(
            client.devicesURL(tailnet: "-")?.absoluteString,
            "https://api.example.com/api/v2/tailnet/-/devices?fields=default"
        )
    }

    @MainActor
    func testDemoModeAnswersWithoutATokenOrARequest() async throws {
        RecordingTailnetProtocol.reset()
        defer { RecordingTailnetProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingTailnetProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let baseURL = URL(string: "https://api.tailscale.test/api/v2")!
        let demo = TailnetAPIClient(baseURL: baseURL, session: session, isDemoMode: true)

        for token in ["", "tskey-test"] {
            let devices = try await demo.devices(for: TailnetImportRequest(tailnet: "-", apiToken: token))

            XCTAssertEqual(devices, TailnetDevice.demoDevices, "Token: '\(token)'")
            XCTAssertEqual(Set(devices.map(\.stableID)).count, devices.count, "Token: '\(token)'")
            XCTAssertTrue(devices.allSatisfy(\.canImportForSSH), "Token: '\(token)'")
            XCTAssertEqual(RecordingTailnetProtocol.requestedURLs, [], "Token: '\(token)'")
        }

        let request = TailnetImportRequest(tailnet: "-", apiToken: "")
        let list = TailnetDeviceList()
        let loopback = TailnetAPIClient(baseURL: URL(string: "http://127.0.0.1:1")!, timeout: 1, isDemoMode: true)
        await list.fetch(
            request,
            load: { try await loopback.devices(for: request) },
            preselecting: { Set($0.map(\.stableID)) }
        ).value
        XCTAssertEqual(list.devices, TailnetDevice.demoDevices)
        XCTAssertEqual(list.selectedIDs.count, TailnetDevice.demoDevices.count)
        XCTAssertNil(list.loadError)

        // The same session does record a request outside demo mode, so the empty lists above mean something.
        let live = TailnetAPIClient(baseURL: baseURL, session: session, isDemoMode: false)
        do {
            _ = try await live.devices(for: TailnetImportRequest(tailnet: "-", apiToken: "tskey-test"))
            XCTFail("The recording protocol fails every request.")
        } catch TailnetImportError.transport {
            XCTAssertEqual(RecordingTailnetProtocol.requestedURLs.first, live.devicesURL(tailnet: "-"))
        }
    }
}

/// Notes every request that a session is about to send and fails it, so nothing reaches the network.
private final class RecordingTailnetProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recordedURLs: [URL?] = []

    static var requestedURLs: [URL?] {
        lock.withLock { recordedURLs }
    }

    static func reset() {
        lock.withLock { recordedURLs = [] }
    }

    /// Records here and not in `startLoading`, so that a request which nobody waits for counts too.
    /// The system may ask more than once for one request.
    override class func canInit(with request: URLRequest) -> Bool {
        lock.withLock { recordedURLs.append(request.url) }
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
