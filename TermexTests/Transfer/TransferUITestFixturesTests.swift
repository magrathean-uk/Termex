import XCTest
@testable import Termex

@MainActor
final class TransferUITestFixturesTests: XCTestCase {
    #if DEBUG
    func testConsecutiveReadsGiveTheSameTransfers() {
        let first = rows()
        let second = rows()

        XCTAssertEqual(first.map(\.remotePath), ["~/upload-demo.bin", "~/verified.log", "~/failed.tar"])
        XCTAssertEqual(second.map(\.id), first.map(\.id))
        XCTAssertEqual(second.map(\.batchID), first.map(\.batchID))
        XCTAssertEqual(second.map(\.createdAt), first.map(\.createdAt))
        XCTAssertEqual(second.map(\.finishedAt), first.map(\.finishedAt))
        XCTAssertEqual(Set(first.map(\.id)).count, 3)
    }

    func testConsecutiveReadsKeepTheLiveActivityUpdateKey() {
        let first = activityUpdateKey()

        XCTAssertEqual(activityUpdateKey(), first)
        XCTAssertNotEqual(first, TermexActivitySnapshot(activeSessions: 1, transfers: []).updateKey)
    }
    #else
    func testReleaseBuildSeedsNothing() {
        XCTAssertTrue(rows().isEmpty)
    }
    #endif

    func testNothingIsSeededWhenDisabled() {
        XCTAssertTrue(TransferUITestFixtures.active(isEnabled: false).isEmpty)
        XCTAssertTrue(TransferUITestFixtures.recent(isEnabled: false).isEmpty)
    }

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
