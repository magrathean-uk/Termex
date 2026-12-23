import XCTest
@testable import Termex

final class IncomingURLRouterTests: XCTestCase {
    func testValidSSHURLIsAvailableOnceForAViewThatAppearsLater() async {
        await MainActor.run {
            let router = IncomingURLRouter.shared
            _ = router.consumePendingSSHInput()
            defer { _ = router.consumePendingSSHInput() }

            router.handle(URL(string: "ssh://deploy@example.com:2200")!)

            XCTAssertEqual(router.consumePendingSSHInput(), "ssh://deploy@example.com:2200")
            XCTAssertNil(router.consumePendingSSHInput())
        }
    }

    func testOnlyTheWindowThatReceivedTheLinkTakesIt() async {
        await MainActor.run {
            let router = IncomingURLRouter.shared
            let url = URL(string: "ssh://deploy@example.com")!
            _ = router.consumePendingSSHInput()
            defer { _ = router.consumePendingSSHInput() }

            // The app and the window report the link in either order.
            router.handle(url)
            router.handle(url, sceneID: "front")
            XCTAssertNil(router.consumePendingSSHInput(sceneID: "other"))
            XCTAssertEqual(router.consumePendingSSHInput(sceneID: "front"), url.absoluteString)

            router.handle(url, sceneID: "front")
            router.handle(url)
            XCTAssertNil(router.consumePendingSSHInput(sceneID: "other"))
            XCTAssertEqual(router.consumePendingSSHInput(sceneID: "front"), url.absoluteString)

            // No server list was open yet, so the first one takes the link.
            router.handle(url)
            XCTAssertEqual(router.consumePendingSSHInput(sceneID: "other"), url.absoluteString)
            XCTAssertNil(router.consumePendingSSHInput(sceneID: "front"))
        }
    }

    func testInvalidURLDoesNotCreatePendingQuickConnectRequest() async {
        await MainActor.run {
            let router = IncomingURLRouter.shared
            _ = router.consumePendingSSHInput()
            defer { _ = router.consumePendingSSHInput() }

            router.handle(URL(string: "https://example.com")!)

            XCTAssertNil(router.consumePendingSSHInput())
        }
    }

    func testSSHURLWithInvalidPortIsStillHandedToTheConfirmationFlow() async {
        await MainActor.run {
            let router = IncomingURLRouter.shared
            _ = router.consumePendingSSHInput()
            defer { _ = router.consumePendingSSHInput() }

            router.handle(URL(string: "ssh://deploy@example.com:70000")!)

            let pending = router.consumePendingSSHInput()
            XCTAssertEqual(pending, "ssh://deploy@example.com:70000")
            XCTAssertEqual(
                QuickConnectParser.evaluate(pending ?? ""),
                .failure(.portOutOfRange)
            )
        }
    }
}
