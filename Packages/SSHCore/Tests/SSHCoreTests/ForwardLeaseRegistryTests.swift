import XCTest
@testable import SSHCore

final class ForwardLeaseRegistryTests: XCTestCase {
    func testActiveEntryRejectsReusedRouteWithDifferentConnectionID() {
        var registry = ForwardLeaseRegistry<String>()
        let handle = SSHForwardHandle()
        let oldConnectionID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let newConnectionID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

        registry.bind(handle, owner: "route-a", connectionID: oldConnectionID)

        XCTAssertNil(
            registry.activeEntry(for: handle, currentConnectionID: newConnectionID)
        )
        XCTAssertEqual(
            registry.activeEntry(for: handle, currentConnectionID: oldConnectionID),
            .init(owner: "route-a", connectionID: oldConnectionID)
        )
    }

    func testRemoveAllFiltersEntriesByOwner() {
        var registry = ForwardLeaseRegistry<String>()
        let keepHandle = SSHForwardHandle()
        let removeHandle = SSHForwardHandle()
        let connectionID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

        registry.bind(keepHandle, owner: "keep", connectionID: connectionID)
        registry.bind(removeHandle, owner: "drop", connectionID: connectionID)

        registry.removeAll { $0.owner == "drop" }

        XCTAssertNotNil(
            registry.activeEntry(for: keepHandle, currentConnectionID: connectionID)
        )
        XCTAssertNil(
            registry.activeEntry(for: removeHandle, currentConnectionID: connectionID)
        )
    }
}
