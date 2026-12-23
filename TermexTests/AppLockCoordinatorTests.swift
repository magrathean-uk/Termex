import Foundation
import LocalAuthentication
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

    // MARK: Lifecycle

    private func makeDefaults(enabled: Bool) throws -> (UserDefaults, () -> Void) {
        let suiteName = "AppLockCoordinatorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(enabled, forKey: "appLockEnabled")
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    func testEnteringBackgroundLocksAnUnlockedEnabledCoordinator() async throws {
        let (defaults, cleanup) = try makeDefaults(enabled: true)
        defer { cleanup() }
        let coordinator = AppLockCoordinator(defaults: defaults, authenticationOverride: { true })
        await coordinator.authenticateIfNeeded()
        XCTAssertFalse(coordinator.isLocked)

        // The coordinator has no grace period: backgrounding locks at once.
        coordinator.applicationDidEnterBackground()

        XCTAssertTrue(coordinator.isLocked)
        XCTAssertNil(coordinator.lastErrorMessage)
    }

    func testEnteringBackgroundDoesNotLockWhenAppLockIsDisabled() throws {
        let (defaults, cleanup) = try makeDefaults(enabled: false)
        defer { cleanup() }
        let coordinator = AppLockCoordinator(defaults: defaults, authenticationOverride: { true })

        coordinator.applicationDidEnterBackground()

        XCTAssertFalse(coordinator.isLocked)
    }

    func testSuccessfulAuthenticationUnlocks() async throws {
        let (defaults, cleanup) = try makeDefaults(enabled: true)
        defer { cleanup() }
        let coordinator = AppLockCoordinator(defaults: defaults, authenticationOverride: { true })
        XCTAssertTrue(coordinator.isLocked)

        await coordinator.authenticateIfNeeded()

        XCTAssertFalse(coordinator.isLocked)
        XCTAssertFalse(coordinator.isAuthenticating)
        XCTAssertNil(coordinator.lastErrorMessage)
    }

    func testFailedAuthenticationStaysLockedAndReportsError() async throws {
        let (defaults, cleanup) = try makeDefaults(enabled: true)
        defer { cleanup() }
        let coordinator = AppLockCoordinator(
            defaults: defaults,
            authenticationOverride: { throw LAError(.authenticationFailed) }
        )

        await coordinator.authenticateIfNeeded()

        XCTAssertTrue(coordinator.isLocked)
        XCTAssertFalse(coordinator.isAuthenticating)
        XCTAssertNotNil(coordinator.lastErrorMessage)

        // A rejected (non-throwing) result must not unlock either.
        let rejecting = AppLockCoordinator(defaults: defaults, authenticationOverride: { false })
        await rejecting.authenticateIfNeeded()
        XCTAssertTrue(rejecting.isLocked)
    }

    func testBecomingActiveAfterBackgroundPromptsOnceAndUnlocks() async throws {
        let (defaults, cleanup) = try makeDefaults(enabled: true)
        defer { cleanup() }
        var prompts = 0
        let coordinator = AppLockCoordinator(defaults: defaults, authenticationOverride: {
            prompts += 1
            return true
        })
        coordinator.applicationDidEnterBackground()

        coordinator.applicationDidBecomeActive()
        for _ in 0..<100 where coordinator.isLocked {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertFalse(coordinator.isLocked)
        XCTAssertEqual(prompts, 1)
    }

    func testTurningTheLockOffNeedsTheOwner() async throws {
        let (defaults, cleanup) = try makeDefaults(enabled: true)
        defer { cleanup() }
        for answer in [Result<Bool, any Error>.success(false), .failure(LAError(.userCancel))] {
            let coordinator = AppLockCoordinator(defaults: defaults, authenticationOverride: { try answer.get() })
            await coordinator.turnOff()
            XCTAssertTrue(coordinator.isEnabled)
            XCTAssertTrue(defaults.bool(forKey: "appLockEnabled"))
            XCTAssertNotNil(coordinator.turnOffMessage)
            XCTAssertFalse(coordinator.isAuthenticating)
        }

        let coordinator = AppLockCoordinator(defaults: defaults, authenticationOverride: { true })
        await coordinator.turnOff()
        XCTAssertFalse(coordinator.isEnabled)
        XCTAssertFalse(coordinator.isLocked)
        XCTAssertFalse(defaults.bool(forKey: "appLockEnabled"))
    }

    func testLockedStateIsWhatDrivesTheShield() throws {
        // ContentGate presents AppLockWindowShield while `isLocked`; see
        // AppLockWindowShieldTests for the window behaviour itself.
        let (defaults, cleanup) = try makeDefaults(enabled: true)
        defer { cleanup() }
        let coordinator = AppLockCoordinator(defaults: defaults, authenticationOverride: { true })
        XCTAssertTrue(coordinator.isLocked)

        coordinator.isEnabled = false

        XCTAssertFalse(coordinator.isLocked)
    }
}
