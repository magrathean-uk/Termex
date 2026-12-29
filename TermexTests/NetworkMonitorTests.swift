import XCTest
@testable import Termex

@MainActor
final class NetworkMonitorTests: XCTestCase {
    private typealias State = NetworkMonitor.PathState

    func testCostIsIndependentOfTheInterface() {
        let monitor = NetworkMonitor(observesDevice: false)
        XCTAssertFalse(monitor.isExpensive)

        monitor.apply(State(isConnected: true, connectionType: .wifi, isExpensive: true))
        XCTAssertTrue(monitor.isExpensive, "a personal hotspot is Wi-Fi")
        XCTAssertEqual(monitor.connectionType, .wifi)

        monitor.apply(State(isConnected: true, connectionType: .cellular, isExpensive: false))
        XCTAssertFalse(monitor.isExpensive)
        XCTAssertEqual(monitor.connectionType, .cellular)
    }

    func testOnlyANewPathStartsRecovery() {
        let monitor = NetworkMonitor(observesDevice: false)
        let first = monitor.connectedPathChangeID

        monitor.apply(State(isConnected: true, connectionType: .wifi, isExpensive: true))
        monitor.apply(State(isConnected: true, connectionType: .wifi, isExpensive: false))
        XCTAssertEqual(monitor.connectedPathChangeID, first, "the cost alone changed")

        monitor.apply(State(isConnected: true, connectionType: .cellular, isExpensive: true))
        let onCellular = monitor.connectedPathChangeID
        XCTAssertNotEqual(onCellular, first)

        monitor.apply(State(isConnected: false, connectionType: .unavailable, isExpensive: false))
        XCTAssertFalse(monitor.isConnected)
        XCTAssertEqual(monitor.connectedPathChangeID, onCellular, "a lost network is not a new path")

        monitor.apply(State(isConnected: true, connectionType: .cellular, isExpensive: true))
        XCTAssertTrue(monitor.isConnected)
        XCTAssertNotEqual(monitor.connectedPathChangeID, onCellular)
    }
}
