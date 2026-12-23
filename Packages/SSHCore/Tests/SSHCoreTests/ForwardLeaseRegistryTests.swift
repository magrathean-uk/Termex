import XCTest
@testable import SSHCore

final class ForwardLeaseRegistryTests: XCTestCase {
    func testAnEntryKeepsTheConnectionItWasBoundToUntilItIsRemoved() {
        var registry = ForwardLeaseRegistry<String>()
        let handle = SSHForwardHandle()
        let other = SSHForwardHandle()
        let connectionID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let newConnectionID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

        registry.bind(handle, owner: "route-a", connectionID: connectionID)
        // The same route again, over a connection that replaced the first one.
        registry.bind(other, owner: "route-a", connectionID: newConnectionID)

        let entry = ForwardLeaseRegistry<String>.Entry(owner: "route-a", connectionID: connectionID)
        XCTAssertEqual(registry.entry(for: handle), entry)
        XCTAssertEqual(registry.remove(handle), entry)
        XCTAssertNil(registry.entry(for: handle))
        XCTAssertEqual(registry.entry(for: other)?.connectionID, newConnectionID)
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
            registry.entry(for: keepHandle)
        )
        XCTAssertNil(
            registry.entry(for: removeHandle)
        )
    }
}
