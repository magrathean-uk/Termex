import SwiftUI
import UIKit
import XCTest
@testable import Termex

@MainActor
final class AppLockWindowShieldTests: XCTestCase {
    func testShieldTakesKeyAbovePresentedHostAndRestoresItOnUnlockAndDetach() throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The app-hosted test did not provide a window scene.")
        }

        let originalKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let hostController = UIViewController()
        let hostWindow = UIWindow(windowScene: scene)
        hostWindow.rootViewController = hostController
        hostWindow.makeKeyAndVisible()

        let modal = UIViewController()
        hostController.present(modal, animated: false)
        XCTAssertTrue(hostController.presentedViewController === modal)

        // Lies in front of the host without being key, so that UIKit has another window to choose if it
        // picks the next key window by itself once the shield is hidden.
        let otherWindow = UIWindow(windowScene: scene)
        otherWindow.rootViewController = UIViewController()
        otherWindow.isHidden = false
        XCTAssertTrue(hostWindow.isKeyWindow)

        let coordinator = AppLockWindowShield.Coordinator()
        defer {
            coordinator.teardown()
            modal.dismiss(animated: false)
            otherWindow.isHidden = true
            otherWindow.rootViewController = nil
            hostWindow.isHidden = true
            hostWindow.rootViewController = nil
            originalKeyWindow?.makeKey()
        }

        coordinator.update(hostWindow: hostWindow, isPresented: true, blocksInput: true)

        let shieldWindow = try XCTUnwrap(
            scene.windows.first {
                $0 !== hostWindow && $0.isKeyWindow && $0.windowLevel > hostWindow.windowLevel
            }
        )
        XCTAssertFalse(shieldWindow.isHidden)
        XCTAssertTrue(hostWindow.accessibilityElementsHidden, "VoiceOver must not reach the sheet behind the shield")
        XCTAssertFalse(shieldWindow.accessibilityElementsHidden)

        coordinator.update(hostWindow: hostWindow, isPresented: false, blocksInput: false)

        XCTAssertTrue(hostWindow.isKeyWindow)
        XCTAssertTrue(shieldWindow.isHidden)
        XCTAssertFalse(hostWindow.accessibilityElementsHidden)

        coordinator.update(hostWindow: hostWindow, isPresented: true, blocksInput: true)
        XCTAssertTrue(shieldWindow.isKeyWindow)
        XCTAssertTrue(hostWindow.accessibilityElementsHidden)

        // The other window was key last before the shield, but the shield took over from the host. Neither
        // the front window nor the last key window is the host now, so only the shield can restore it.
        otherWindow.makeKey()
        shieldWindow.makeKey()
        XCTAssertTrue(shieldWindow.isKeyWindow)

        coordinator.setHostWindow(nil)

        XCTAssertTrue(hostWindow.isKeyWindow, "detaching must give the keyboard back to the window that had it")
        XCTAssertTrue(shieldWindow.isHidden)
        XCTAssertFalse(hostWindow.accessibilityElementsHidden)
    }

    func testLockedAppIsCoveredUntilItIsUnlocked() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The app-hosted test did not provide a window scene.")
        }
        let suite = "AppLockWindowShieldTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "appLockEnabled")
        let appLock = AppLockCoordinator(defaults: defaults, authenticationOverride: { true })

        let originalKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: Color.clear
                .modifier(AppLockProtection(appLock: appLock))
                .environment(\.scenePhase, .active)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            originalKeyWindow?.makeKey()
            defaults.removePersistentDomain(forName: suite)
        }
        func waitUntil(covered: Bool) async throws -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                let hasShield = scene.windows.contains {
                    $0 !== window && !$0.isHidden && $0.isKeyWindow && $0.windowLevel > window.windowLevel
                }
                if hasShield == covered, window.accessibilityElementsHidden == covered { return true }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            return false
        }

        let covered = try await waitUntil(covered: true)
        XCTAssertTrue(covered, "a locked app shows its content")
        XCTAssertTrue(appLock.isLocked)

        await appLock.authenticateIfNeeded()

        XCTAssertFalse(appLock.isLocked)
        let uncovered = try await waitUntil(covered: false)
        XCTAssertTrue(uncovered)
    }

    func testStartupFailureScreenLocksAgainInTheBackground() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The app-hosted test did not provide a window scene.")
        }
        let suite = "AppLockWindowShieldTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "appLockEnabled")
        let appLock = AppLockCoordinator(defaults: defaults, authenticationOverride: { true })
        await appLock.authenticateIfNeeded()
        XCTAssertFalse(appLock.isLocked)

        let originalKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: FatalErrorView(message: "The store could not be opened.", appLock: appLock) {}
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            originalKeyWindow?.makeKey()
            defaults.removePersistentDomain(forName: suite)
            // The app that hosts the tests heard the notification too.
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        }

        // The screen listens once it has appeared, so the notification is repeated until it does.
        let deadline = Date().addingTimeInterval(5)
        while !appLock.isLocked, Date() < deadline {
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(appLock.isLocked)
    }
}
