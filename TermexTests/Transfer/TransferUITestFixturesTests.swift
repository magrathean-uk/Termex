import XCTest
@testable import Termex

@MainActor
final class TransferUITestFixturesTests: XCTestCase {
    #if DEBUG
    #else
    func testReleaseBuildSeedsNothing() {
        XCTAssertTrue(rows().isEmpty)
    }
    #endif

    private func rows() -> [TransferRecord] {
        TransferUITestFixtures.active(isEnabled: true) + TransferUITestFixtures.recent(isEnabled: true)
    }

    #if DEBUG
    private func activityUpdateKey() -> [String] {
        let transfers = TransferUITestFixtures.active(isEnabled: true).map {
            TermexActivityTransfer(
                id: $0.id.uuidString,
                phase: .running,
                isUpload: $0.kind == .upload,
                bytesTransferred: $0.bytesTransferred,
                bytesTotal: $0.bytesTotal
            )
        }
        return TermexActivitySnapshot(activeSessions: 1, transfers: transfers).updateKey
    }
    #endif
}
