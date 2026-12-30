import CloudKit
import XCTest
@testable import Termex

@MainActor
final class CloudKitSyncStatusTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        keepLogLinesOutOfTheApp()
    }

    private func makeDefaults() throws -> (UserDefaults, () -> Void) {
        let suite = "CloudKitSyncStatusTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    private func event(
        _ kind: CloudKitSyncStatus.Kind, at seconds: TimeInterval, failed code: CKError.Code? = nil
    ) -> CloudKitSyncStatus.EndedEvent {
        .init(
            kind: kind,
            endDate: Date(timeIntervalSince1970: seconds),
            errorCodes: code.map { [CloudKitErrorCode(domain: CKErrorDomain, code: $0.rawValue)] }
        )
    }

    func testAFailureStaysUntilTheSameWorkSucceeds() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let status = CloudKitSyncStatus(defaults: defaults)
        XCTAssertNil(status.failure)

        status.record(event(.exporting, at: 10, failed: .quotaExceeded))
        status.record(event(.importing, at: 20))
        XCTAssertEqual(status.failure, .storageFull, "an import does not make up for a failed export")
        XCTAssertEqual(status.lastSuccess, Date(timeIntervalSince1970: 20))

        status.record(event(.exporting, at: 30))
        XCTAssertNil(status.failure)
        XCTAssertEqual(CloudKitSyncStatus(defaults: defaults).lastSuccess, Date(timeIntervalSince1970: 30))
    }

    func testSetupAloneIsNoSync() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let status = CloudKitSyncStatus(defaults: defaults)

        status.record(event(.setup, at: 10, failed: .notAuthenticated))
        XCTAssertEqual(status.failure, .signedOut)
        status.record(event(.setup, at: 20))
        XCTAssertNil(status.failure)
        XCTAssertNil(status.lastSuccess)
    }

    func testTheReasonIsFoundInsideAPartialFailure() {
        let inner = NSError(domain: CKErrorDomain, code: CKError.Code.quotaExceeded.rawValue)
        let partial = NSError(
            domain: CKErrorDomain,
            code: CKError.Code.partialFailure.rawValue,
            userInfo: [CKPartialErrorsByItemIDKey: ["record name": inner]]
        )
        let outer = NSError(domain: NSCocoaErrorDomain, code: 134_419, userInfo: [NSUnderlyingErrorKey: partial])

        XCTAssertEqual(CloudKitSyncFailure(Array(CloudKitErrorCode.all(in: outer))), .storageFull)
        XCTAssertEqual(CloudKitSyncFailure([CloudKitErrorCode(domain: NSCocoaErrorDomain, code: 134_400)]), .signedOut)
        XCTAssertEqual(CloudKitSyncFailure([]), .other)
    }

    func testStatusLineNamesWhatStopsTheSync() {
        func line(
            _ selected: SyncMode, launched: SyncMode, demo: Bool = false,
            account: CloudKitSyncFailure? = nil, failure: CloudKitSyncFailure? = nil, lastSuccess: Date? = nil
        ) -> SyncStatusLine? {
            SyncStatusLine(
                selected: selected, launched: launched, isDemoMode: demo,
                accountProblem: account, failure: failure, lastSuccess: lastSuccess
            )
        }
        XCTAssertNil(line(.localOnly, launched: .localOnly))
        XCTAssertNil(line(.localOnly, launched: .localOnly, failure: .other))
        XCTAssertEqual(line(.appleCloud, launched: .localOnly, account: .signedOut)?.isProblem, true)
        XCTAssertEqual(line(.appleCloud, launched: .localOnly)?.isProblem, false)
        XCTAssertEqual(
            line(.appleCloud, launched: .appleCloud, failure: .storageFull, lastSuccess: .now)?.text,
            CloudKitSyncFailure.storageFull.message
        )
        XCTAssertEqual(line(.appleCloud, launched: .appleCloud, lastSuccess: .now)?.isProblem, false)
        XCTAssertEqual(line(.appleCloud, launched: .localOnly, demo: true, failure: .other)?.isProblem, false)
    }

    func testDemoModeOpensTheStoreWithoutICloudAndKeepsTheChoice() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        defaults.set(SyncMode.appleCloud.rawValue, forKey: SyncMode.defaultsKey)
        XCTAssertEqual(SyncMode.current(in: defaults), .appleCloud)

        defaults.set(true, forKey: AppModeManager.demoModeDefaultsKey)
        XCTAssertEqual(SyncMode.current(in: defaults), .localOnly)

        defaults.set(false, forKey: AppModeManager.demoModeDefaultsKey)
        XCTAssertEqual(SyncMode.current(in: defaults), .appleCloud)
    }
}
