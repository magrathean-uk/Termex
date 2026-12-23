import XCTest
@testable import Termex

@MainActor
final class SharedServerDiscoveryTests: XCTestCase {
    func testDemoModeListsASampleWithoutSearchingTheNetwork() {
        let discovery = SharedServerDiscovery(isDemoMode: { true })
        defer { discovery.stop() }

        discovery.start()

        XCTAssertFalse(discovery.isBrowsing)
        XCTAssertEqual(discovery.state, .ready)
        XCTAssertFalse(discovery.services.isEmpty)
    }

    func testAFailedLookupIsNotShownAsResolving() {
        var service = DiscoveredSSHService(id: "s", serviceName: "Office", hostName: nil, port: nil)
        XCTAssertEqual(service.endpointDescription, "Resolving")

        service.finishLookup(hostName: nil, port: nil)
        XCTAssertTrue(service.lookupFailed)
        XCTAssertFalse(service.canSave)
        XCTAssertNotEqual(service.endpointDescription, "Resolving")

        service.finishLookup(hostName: "office.local", port: 22)
        XCTAssertFalse(service.lookupFailed)
        XCTAssertEqual(service.endpointDescription, "office.local:22")

        // A late failure does not take away an address that was found.
        service.finishLookup(hostName: nil, port: nil)
        XCTAssertFalse(service.lookupFailed)
        XCTAssertTrue(service.canSave)
    }
}
