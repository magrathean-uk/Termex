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

        let coordinator = AppLockWindowShield.Coordinator()
        defer {
            coordinator.teardown()
            modal.dismiss(animated: false)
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

        coordinator.update(hostWindow: hostWindow, isPresented: false, blocksInput: false)

        XCTAssertTrue(hostWindow.isKeyWindow)
        XCTAssertTrue(shieldWindow.isHidden)

        coordinator.update(hostWindow: hostWindow, isPresented: true, blocksInput: true)
        XCTAssertTrue(shieldWindow.isKeyWindow)

        coordinator.setHostWindow(nil)

        XCTAssertTrue(shieldWindow.isHidden)
    }
}
