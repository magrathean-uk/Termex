import Foundation
import XCTest
@testable import Termex

/// Runs the delayed form updates when the test says so.
@MainActor
private final class ManualDelay {
    private var updates: [@MainActor () -> Void] = []

    func hold(_ update: @escaping @MainActor @Sendable () -> Void) { updates.append(update) }

    func runAll() {
        let due = updates
        updates = []
        due.forEach { $0() }
    }
}

/// What the key and the certificate form have in common.
@MainActor
private protocol FileForm: AnyObject {
    var name: String { get set }
    var draft: String { get set }
    var errorMessage: String? { get }
    var isFilePending: Bool { get }
    func loadFile(url: URL)
    func discardPendingFile()
}

extension KeyImportViewModel: FileForm {
    fileprivate var draft: String { get { keyText } set { keyText = newValue } }
}

extension CertificateImportViewModel: FileForm {
    fileprivate var draft: String { get { certText } set { certText = newValue } }
}

/// Import Key and Re-import Key share one form model, Import Certificate has its own.
@MainActor
final class PickedFileUpdateTests: XCTestCase {
    private func forEachForm(_ body: (any FileForm, ManualDelay) throws -> Void) rethrows {
        let keyDelay = ManualDelay()
        try body(KeyImportViewModel(updateDelay: keyDelay.hold), keyDelay)
        let certificateDelay = ManualDelay()
        try body(CertificateImportViewModel(updateDelay: certificateDelay.hold), certificateDelay)
    }

    private func makeFile(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testAFileFillsTheFormAndItsEmptyName() throws {
        let file = try makeFile("example.txt", Data("file text".utf8))
        forEachForm { form, delay in
            form.loadFile(url: file)
            XCTAssertTrue(form.isFilePending, "Save would use the older text")
            XCTAssertEqual(form.draft, "")
            delay.runAll()
            XCTAssertFalse(form.isFilePending)
            XCTAssertEqual(form.draft, "file text")
            XCTAssertEqual(form.name, "example")

            form.name = "Own name"
            form.loadFile(url: file)
            delay.runAll()
            XCTAssertEqual(form.name, "Own name")
        }
    }

    func testANewerFileReplacesTheEarlierOne() throws {
        let first = try makeFile("first.txt", Data("first".utf8))
        let second = try makeFile("second.txt", Data("second".utf8))
        forEachForm { form, delay in
            form.loadFile(url: first)
            form.loadFile(url: second)
            delay.runAll()
            XCTAssertEqual(form.draft, "second")
            XCTAssertEqual(form.name, "second")
            XCTAssertFalse(form.isFilePending)
        }
    }

    func testANewerErrorIsNotCleared() throws {
        let good = try makeFile("good.txt", Data("good".utf8))
        let missing = good.deletingLastPathComponent().appendingPathComponent("missing.txt")
        let binary = try makeFile("binary.txt", Data([0xFF, 0xFE, 0xFF]))
        for bad in [missing, binary] {
            forEachForm { form, delay in
                form.draft = "draft"
                form.loadFile(url: good)
                form.loadFile(url: bad)
                let message = form.errorMessage
                XCTAssertNotNil(message)
                XCTAssertFalse(form.isFilePending)
                delay.runAll()
                XCTAssertEqual(form.errorMessage, message)
                XCTAssertEqual(form.draft, "draft")

                form.loadFile(url: good)
                delay.runAll()
                XCTAssertNil(form.errorMessage)
                XCTAssertEqual(form.draft, "good")
            }
        }
    }

    func testTextEditedMeanwhileStays() throws {
        let file = try makeFile("example.txt", Data("file text".utf8))
        forEachForm { form, delay in
            form.loadFile(url: file)
            form.draft = "typed"
            delay.runAll()
            XCTAssertEqual(form.draft, "typed")
            XCTAssertEqual(form.name, "")
            XCTAssertFalse(form.isFilePending, "Save stayed blocked")
        }
    }

    func testAClosedFormGetsNothingAndCanLoadAgain() throws {
        let file = try makeFile("example.txt", Data("file text".utf8))
        forEachForm { form, delay in
            form.loadFile(url: file)
            form.discardPendingFile()
            XCTAssertFalse(form.isFilePending)
            delay.runAll()
            XCTAssertEqual(form.draft, "")

            form.loadFile(url: file)
            delay.runAll()
            XCTAssertEqual(form.draft, "file text")
        }
    }
}
