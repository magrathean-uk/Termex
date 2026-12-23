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

    func testDemoModeAnswersWithoutATokenOrARequest() async throws {
        // Port 1 refuses every request, so an answer proves that none was sent.
        let client = TailnetAPIClient(baseURL: URL(string: "http://127.0.0.1:1")!, timeout: 1, isDemoMode: true)

        let devices = try await client.devices(for: TailnetImportRequest(tailnet: "-", apiToken: ""))

        XCTAssertEqual(devices, TailnetDevice.demoDevices)
        XCTAssertTrue(devices.allSatisfy(\.canImportForSSH))
    }
}
