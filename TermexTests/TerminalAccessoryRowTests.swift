import CoreGraphics
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class TerminalAccessoryRowTests: XCTestCase {
    func testNominalAccessoryRowIsFiftyTwoPoints() {
        XCTAssertEqual(ExtraKeyLayout.nominalAccessoryHeight, 52)
    }

    func testFourHundredPointSurfaceWithNominalBarGivesTwentyRows() {
        let rows = ExtraKeyLayout.wholeRows(
            surfaceHeight: 400,
            accessoryHeight: ExtraKeyLayout.nominalAccessoryHeight,
            cellHeight: 17
        )
        XCTAssertEqual(rows, 20)
    }

    func testSeparateTransferRowWouldHaveCostRows() {
        // The removed chrome reserved at least 44 points for controls plus 44 for progress.
        let old = ExtraKeyLayout.wholeRows(
            surfaceHeight: 400,
            accessoryHeight: ExtraKeyLayout.nominalAccessoryHeight + 88,
            cellHeight: 17
        )
        XCTAssertLessThan(old, 20)
    }

    func testRowsNeverNegativeAndHandleBadCellHeight() {
        XCTAssertEqual(ExtraKeyLayout.wholeRows(surfaceHeight: 30, accessoryHeight: 52, cellHeight: 17), 0)
        XCTAssertEqual(ExtraKeyLayout.wholeRows(surfaceHeight: 400, accessoryHeight: 52, cellHeight: 0), 0)
    }

    func testCollapseOnlyHidesRowWithHardwareKeyboard() {
        XCTAssertFalse(ExtraKeyLayout.isAccessoryVisible(collapsed: true, hardwareKeyboardConnected: true))
        XCTAssertTrue(ExtraKeyLayout.isAccessoryVisible(collapsed: true, hardwareKeyboardConnected: false))
        XCTAssertTrue(ExtraKeyLayout.isAccessoryVisible(collapsed: false, hardwareKeyboardConnected: true))
    }

    func testTransferProgressDoesNotNeedExtraHeight() {
        // Progress rides on the Files control, so running transfers leave the row height unchanged.
        let record = TransferRecord(serverID: "s", kind: .upload, localPath: "/l", remotePath: "/r", bytesTotal: 200)
        record.state = .running
        record.bytesTransferred = 50
        XCTAssertEqual(TransferProgressSummary.fraction(for: [record]), 0.25)
        XCTAssertNil(TransferProgressSummary.fraction(for: []))
        record.state = .completedVerified
        XCTAssertNil(TransferProgressSummary.fraction(for: [record]))
    }

    func testProgressCountsDuplicateRecordOnce() {
        let record = TransferRecord(serverID: "s", kind: .download, localPath: "/l", remotePath: "/r", bytesTotal: 100)
        record.state = .running
        record.bytesTransferred = 100
        XCTAssertEqual(TransferProgressSummary.fraction(for: [record, record]), 1)
    }

    func testReportShowsUnknownGridUntilSizeIsKnown() {
        XCTAssertEqual(ConnectionReportView.gridSummary(nil), "Unknown")
        XCTAssertEqual(ConnectionReportView.gridSummary((columns: 0, rows: 0)), "Unknown")
        XCTAssertEqual(ConnectionReportView.gridSummary((columns: 80, rows: 24)), "80 × 24")
    }

    func testEnvironmentSummaryIsNotConnectionConfirmation() {
        for status in [TerminalSessionEngine.EnvironmentalStatus.good, .moderate, .poor] {
            XCTAssertTrue(ConnectionReportView.environmentSummary(status).contains("not a connection check"))
        }
    }

    func testCloseAndDisconnectStateConsequences() {
        XCTAssertEqual(TerminalSessionToolbar.closeTitle(isConnected: true), "Disconnect")
        XCTAssertEqual(TerminalSessionToolbar.closeTitle(isConnected: false), "Close Session")
    }

    // MARK: Update Key & Reconnect

    func testUpdatingAHostKeyTrustsOnlyTheKeyThatWasShown() async throws {
        let schema = Schema([KnownHostRecord.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        context.insert(KnownHostRecord(hostname: "Example.COM", port: 22, keyFingerprint: "SHA256:old", keyType: "ssh-rsa"))
        context.insert(KnownHostRecord(hostname: "example.com", port: 22, keyFingerprint: "SHA256:older", keyType: "ssh-rsa"))
        context.insert(KnownHostRecord(hostname: "example.com", port: 2222, keyFingerprint: "SHA256:other", keyType: "ssh-rsa"))
        try context.save()

        let store = KnownHostsStore.shared
        let shown = KnownHostTrustRequest(
            hostname: "example.com", port: 22, fingerprint: "SHA256:shown", keyType: "ssh-ed25519"
        )
        do {
            try await store.validate(shown, container: container)
            XCTFail("The new key must be reported as changed first")
        } catch KnownHostsError.keyMismatch {
        }
        try await store.replaceKey(with: "SHA256:shown", hostname: "example.com", port: 22, container: container)

        let stored = try ModelContext(container).fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(stored.map(\.keyFingerprint).sorted(), ["SHA256:other", "SHA256:shown"])
        XCTAssertEqual(stored.first { $0.port == 22 }?.keyType, "ssh-ed25519", "the next connection asks for this type")

        // A third key is a changed key again, not a first contact that asks for trust.
        do {
            try await store.validate(
                KnownHostTrustRequest(hostname: "example.com", port: 22, fingerprint: "SHA256:third", keyType: "ssh-ed25519"),
                container: container
            )
            XCTFail("A key that was never shown must be reported as changed")
        } catch KnownHostsError.keyMismatch {
        }

        try await store.validate(shown, container: container)
        let reconnected = try ModelContext(container).fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(reconnected.first { $0.port == 22 }?.keyType, "ssh-ed25519")
    }
}
