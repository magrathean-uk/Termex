import XCTest
@testable import ConfigKit

final class SSHConfigKitTests: XCTestCase {
    func testResolveAllHostsParsesIPv6BindAddresses() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configURL = directory.appendingPathComponent("config")
        try """
        Host ipv6
          HostName example.com
          LocalForward [::1]:8080 127.0.0.1:80
          RemoteForward [fe80::1]:9090 127.0.0.1:90
          DynamicForward [::1]:1080
        """.write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        let host = try XCTUnwrap(resolver.resolve(host: "ipv6"))

        XCTAssertEqual(host.localForwards.count, 1)
        XCTAssertEqual(host.localForwards[0].kind, .local)
        XCTAssertEqual(host.localForwards[0].bindAddress, "::1")
        XCTAssertEqual(host.localForwards[0].bindPort, 8080)
        XCTAssertEqual(host.localForwards[0].targetHost, "127.0.0.1")
        XCTAssertEqual(host.localForwards[0].targetPort, 80)

        XCTAssertEqual(host.remoteForwards.count, 1)
        XCTAssertEqual(host.remoteForwards[0].kind, .remote)
        XCTAssertEqual(host.remoteForwards[0].bindAddress, "fe80::1")
        XCTAssertEqual(host.remoteForwards[0].bindPort, 9090)
        XCTAssertEqual(host.remoteForwards[0].targetHost, "127.0.0.1")
        XCTAssertEqual(host.remoteForwards[0].targetPort, 90)

        XCTAssertEqual(host.dynamicForwards.count, 1)
        XCTAssertEqual(host.dynamicForwards[0].kind, .dynamic)
        XCTAssertEqual(host.dynamicForwards[0].bindAddress, "::1")
        XCTAssertEqual(host.dynamicForwards[0].bindPort, 1080)
    }
}
