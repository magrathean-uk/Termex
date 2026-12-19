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
