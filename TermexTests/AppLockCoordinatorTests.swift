import Foundation
import XCTest
@testable import Termex

@MainActor
final class AppLockCoordinatorTests: XCTestCase {
    func testEnabledLockStartsLockedAfterRelaunch() throws {
        let suiteName = "AppLockCoordinatorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "appLockEnabled")

        let coordinator = AppLockCoordinator(defaults: defaults)

        XCTAssertTrue(coordinator.isEnabled)
        XCTAssertTrue(coordinator.isLocked)
    }

    func testDisabledLockStartsUnlocked() throws {
        let suiteName = "AppLockCoordinatorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = AppLockCoordinator(defaults: defaults)

        XCTAssertFalse(coordinator.isEnabled)
        XCTAssertFalse(coordinator.isLocked)
    }
}
