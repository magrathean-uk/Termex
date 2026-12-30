import SwiftUI
import XCTest
@testable import Termex

@MainActor
private final class FakeUploadEngine: UploadEnqueuing {
    let serverID: String
    var serverName: String
    private(set) var uploads: [(files: [URL], folder: String)] = []

    init(serverID: String = "server-1", serverName: String = "203.0.113.7") {
        self.serverID = serverID
        self.serverName = serverName
    }

    func enqueueConfirmedUpload(localFiles: [URL], to remoteDir: String) {
        uploads.append((localFiles, remoteDir))
    }
}

@MainActor
final class UploadPickerCoordinatorTests: XCTestCase {
    private let mib: Int64 = 1024 * 1024
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        super.setUp()
        suite = "UploadPickerCoordinatorTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func coordinator(sizes: [String: Int64]) -> UploadPickerCoordinator {
        UploadPickerCoordinator(defaults: defaults, sizeOf: { sizes[$0.lastPathComponent] ?? 0 })
    }

    private func urls(_ names: String...) -> [URL] {
        names.map { URL(fileURLWithPath: "/tmp/\($0)") }
    }

    // MARK: Destination

    func testDestinationFromTheShellReport() {
        let cases: [(name: String, path: String?, count: Int, stale: Int, expected: UploadDestination)] = [
            // No report means the deliberate home fallback.
            ("never reported", nil, 0, 0, .homeFallback),
            // A report after the last event is current.
            ("current report", "/srv/app", 3, 2, .folder("/srv/app")),
            // Equal counts leave the report stale.
            ("stale report", "/srv/app", 3, 3, .needsConfirmation(lastKnown: "/srv/app")),
            // An empty report is unknown.
            ("empty report", "  ", 2, 0, .needsConfirmation(lastKnown: nil)),
        ]
        for testCase in cases {
            XCTAssertEqual(
                UploadDestination.resolve(reportedPath: testCase.path, reportCount: testCase.count, staleThroughCount: testCase.stale),
                testCase.expected, testCase.name
            )
        }
    }

    func testFolderOnAnotherMachineIsNeverTakenAsTheDestination() {
        let destination = UploadDestination.resolve(
            reportedPath: "/home/me", reportCount: 3, staleThroughCount: 2, otherHost: "db1"
        )
        XCTAssertEqual(destination, .needsConfirmation(lastKnown: "/home/me", otherHost: "db1"))
        let sut = coordinator(sizes: ["a": 1])
        sut.submit(urls: urls("a"), engine: FakeUploadEngine(), destination: destination)
        XCTAssertEqual(sut.prompt?.suggestedFolder, "~")
        XCTAssertTrue(PreTransferWarningSheet.folderNotice(for: sut.prompt!).contains("db1"))
    }

    func testInsideTmuxOnlyTheAnswerOfTmuxIsAFolder() {
        XCTAssertEqual(UploadDestination.folder("/home/me").insideTmux(paneFolder: "/srv/app"), .folder("/srv/app"))
        XCTAssertEqual(
            UploadDestination.folder("/home/me").insideTmux(paneFolder: nil),
            .needsConfirmation(lastKnown: "/home/me")
        )
        XCTAssertEqual(UploadDestination.homeFallback.insideTmux(paneFolder: nil), .needsConfirmation(lastKnown: nil))
    }

    // MARK: Warning

    func testSmallKnownBatchEnqueuesImmediately() {
        let engine = FakeUploadEngine()
        let sut = coordinator(sizes: ["a": mib])
        let result = sut.submit(urls: urls("a"), engine: engine, destination: .folder("/srv"))
        guard case .enqueued(let plan) = result else { return XCTFail("expected enqueue") }
        XCTAssertEqual(plan.folder, "/srv")
        XCTAssertEqual(engine.uploads.count, 1)
        XCTAssertNil(sut.prompt)
    }

    func testPromptDescribesWholeBatchNotFirstQualifyingFile() {
        let engine = FakeUploadEngine()
        let sut = coordinator(sizes: ["small": 10 * mib, "big": 60 * mib, "other": 30 * mib])
        sut.submit(urls: urls("small", "big", "other"), engine: engine, serverName: "Build box", destination: .folder("/srv"))
        guard let prompt = sut.prompt else { return XCTFail("expected a prompt") }
        XCTAssertEqual(prompt.count, 3)
        XCTAssertEqual(prompt.totalBytes, 100 * mib)
        XCTAssertEqual(prompt.serverName, "Build box")
        XCTAssertTrue(engine.uploads.isEmpty)
        let summary = PreTransferWarningSheet.summary(for: prompt)
        XCTAssertTrue(summary.contains("3 files"))
        XCTAssertTrue(summary.contains("/srv"))
        XCTAssertTrue(summary.contains("Build box"))
        XCTAssertFalse(summary.contains("server-1"))
    }

    func testManySmallFilesWhoseTotalIsLargeStillWarn() {
        let engine = FakeUploadEngine()
        let sut = coordinator(sizes: ["a": 30 * mib, "b": 30 * mib])
        XCTAssertEqual(
            sut.submit(urls: urls("a", "b"), engine: engine, destination: .folder("/srv")),
            .awaitingConfirmation
        )
    }

    func testConfirmEnqueuesCapturedPlanWholeBatchToCapturedFolder() {
        let engine = FakeUploadEngine()
        let sut = coordinator(sizes: ["a": 60 * mib, "b": mib])
        let selection = urls("a", "b")
        sut.submit(urls: selection, engine: engine, destination: .folder("/srv/old"))
        // Nothing the caller does afterwards can change the captured folder; confirm has no folder input.
        sut.confirm(dontShowAgain: false)
        XCTAssertEqual(engine.uploads.count, 1)
        XCTAssertEqual(engine.uploads[0].files, selection)
        XCTAssertEqual(engine.uploads[0].folder, "/srv/old")
        XCTAssertNil(sut.prompt)
    }

    func testSheetDismissalDropsThePromptAndPendingEngineLikeCancel() {
        for dismissInteractively in [true, false] {
            let sut = coordinator(sizes: ["a": 60 * mib])
            var engine: FakeUploadEngine? = FakeUploadEngine()
            weak var retainedEngine = engine
            XCTAssertEqual(
                sut.submit(urls: urls("a"), engine: engine!, destination: .folder("/srv")),
                .awaitingConfirmation
            )
            engine = nil
            XCTAssertNotNil(retainedEngine)

            if dismissInteractively {
                sut.promptBinding.wrappedValue = nil
            } else {
                sut.cancel()
            }

            XCTAssertNil(sut.prompt)
            XCTAssertNil(retainedEngine)
            XCTAssertNil(sut.confirm(dontShowAgain: true))
            XCTAssertFalse(defaults.bool(forKey: UploadPickerCoordinator.hideLargeTransferWarningKey))
        }
    }

    func testDontShowAgainSuppressesWarningForEveryRoute() {
        let engine = FakeUploadEngine()
        let terminalRoute = coordinator(sizes: ["a": 60 * mib])
        XCTAssertEqual(
            terminalRoute.submitFromTerminal(urls: urls("a"), engine: engine, destination: .folder("/srv")),
            .awaitingConfirmation
        )
        XCTAssertEqual(terminalRoute.prompt?.showsLargeTransferWarning, true)
        terminalRoute.confirm(dontShowAgain: true)

        XCTAssertEqual(
            terminalRoute.submitFromTerminal(urls: urls("a"), engine: engine, destination: .folder("/other")),
            .awaitingConfirmation
        )
        XCTAssertEqual(terminalRoute.prompt?.showsLargeTransferWarning, false)
        XCTAssertEqual(terminalRoute.prompt?.destination, .folder("/other"))
        XCTAssertEqual(engine.uploads.count, 1)
        terminalRoute.confirm(dontShowAgain: false)

        // A second coordinator (the file browser's) shares the same preference.
        let browserRoute = coordinator(sizes: ["a": 60 * mib])
        let result = browserRoute.submit(urls: urls("a"), engine: engine, destination: .folder("/srv"))
        guard case .enqueued = result else { return XCTFail("preference ignored") }
        XCTAssertEqual(engine.uploads.map(\.folder), ["/srv", "/other", "/srv"])
    }

    func testSecondBatchIsRefusedWhileOneWaits() {
        let engine = FakeUploadEngine()
        let sut = coordinator(sizes: ["a": 60 * mib, "b": mib])
        sut.submit(urls: urls("a"), engine: engine, destination: .folder("/one"))
        XCTAssertEqual(sut.submit(urls: urls("b"), engine: engine, destination: .folder("/two")), .rejected)
        sut.confirm(dontShowAgain: false)
        XCTAssertEqual(engine.uploads.map(\.folder), ["/one"])
    }

    // MARK: Destination confirmation

    func testHomeFallbackIsLabelledAndUsesHome() {
        let engine = FakeUploadEngine()
        let sut = coordinator(sizes: ["a": 60 * mib])
        sut.submit(urls: urls("a"), engine: engine, destination: .homeFallback)
        XCTAssertTrue(PreTransferWarningSheet.summary(for: sut.prompt!).contains("home folder"))
        let plan = sut.confirm(dontShowAgain: false)
        XCTAssertEqual(plan?.folder, "~")
        XCTAssertEqual(plan?.isHomeFallback, true)
    }

    func testStaleFolderRequiresValidChoiceAndUsesIt() {
        defaults.set(true, forKey: UploadPickerCoordinator.hideLargeTransferWarningKey)
        let engine = FakeUploadEngine()
        let sut = coordinator(sizes: ["a": 1])
        let result = sut.submit(urls: urls("a"), engine: engine, destination: .needsConfirmation(lastKnown: "/srv/old"))
        XCTAssertEqual(result, .awaitingConfirmation)
        XCTAssertEqual(sut.prompt?.suggestedFolder, "/srv/old")
        XCTAssertTrue(engine.uploads.isEmpty)
        sut.cancel()
        sut.submit(urls: urls("a"), engine: engine, destination: .needsConfirmation(lastKnown: nil))
        XCTAssertNil(sut.confirm(dontShowAgain: false, folder: nil))
        XCTAssertNil(sut.confirm(dontShowAgain: false, folder: "relative/dir"))
        XCTAssertNotNil(sut.prompt, "invalid input keeps the prompt open")
        XCTAssertTrue(engine.uploads.isEmpty)
        let plan = sut.confirm(dontShowAgain: false, folder: " /srv/new ")
        XCTAssertEqual(plan?.folder, "/srv/new")
        XCTAssertEqual(engine.uploads.map(\.folder), ["/srv/new"])
    }

    func testValidatedFolder() {
        XCTAssertEqual(UploadPickerCoordinator.validatedFolder("~"), "~")
        XCTAssertEqual(UploadPickerCoordinator.validatedFolder("~/x"), "~/x")
        XCTAssertNil(UploadPickerCoordinator.validatedFolder(""))
        XCTAssertNil(UploadPickerCoordinator.validatedFolder("~user"))
    }
}

@MainActor
final class OverwriteSheetLocationTests: XCTestCase {
    func testLocationSplitsFolderAndName() {
        let location = OverwriteSheet.location(of: "/srv/app/report.txt", containerPath: "/nowhere")
        XCTAssertEqual(location.folder, "/srv/app")
        XCTAssertEqual(location.name, "report.txt")
        XCTAssertEqual(OverwriteSheet.location(of: "~/a.txt", containerPath: "/nowhere").folder, "~")
        XCTAssertEqual(OverwriteSheet.location(of: "a.txt", containerPath: "/nowhere").folder, "the current folder")
    }
}
