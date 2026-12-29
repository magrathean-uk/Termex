import Foundation
import XCTest
@testable import Termex

/// Import Key and Re-import Key share one form model, Import Certificate has its own.
@MainActor
final class PickedFileTests: XCTestCase {
    private let readError = CocoaError(.fileReadNoPermission)

    private func makeFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testAFailedPickerIsReportedAndTheKeyDraftStays() async throws {
        let model = KeyImportViewModel()
        model.filePicked(.success([try makeFile("first draft")]))
        await waitUntil { model.keyText == "first draft" }
        model.name = "Example"

        model.filePicked(.failure(readError))
        XCTAssertEqual(model.errorMessage, UserFacingMessage.keyImport(readError))
        XCTAssertEqual(model.keyText, "first draft")
        XCTAssertEqual(model.name, "Example")

        model.filePicked(.success([try makeFile("second draft")]))
        await waitUntil { model.keyText == "second draft" }
        XCTAssertEqual(model.keyText, "second draft")
        XCTAssertNil(model.errorMessage)
    }

    func testAFailedPickerIsReportedAndTheCertificateDraftStays() async throws {
        let model = CertificateImportViewModel()
        model.filePicked(.success([try makeFile("first draft")]))
        await waitUntil { model.certText == "first draft" }
        model.name = "Example"

        model.filePicked(.failure(readError))
        XCTAssertEqual(model.errorMessage, UserFacingMessage.certificateImport(readError))
        XCTAssertEqual(model.certText, "first draft")
        XCTAssertEqual(model.name, "Example")

        model.filePicked(.success([try makeFile("second draft")]))
        await waitUntil { model.certText == "second draft" }
        XCTAssertEqual(model.certText, "second draft")
        XCTAssertNil(model.errorMessage)
    }

    func testCancellingOrPickingNothingStaysQuiet() {
        let results: [Result<[URL], any Error>] = [
            .success([]), .failure(CocoaError(.userCancelled)), .failure(CancellationError()),
            .failure(NSError(domain: NSCocoaErrorDomain, code: CocoaError.userCancelled.rawValue))
        ]
        for result in results {
            let key = KeyImportViewModel()
            key.keyText = "draft"
            key.filePicked(result)
            XCTAssertNil(key.errorMessage, "\(result)")
            XCTAssertEqual(key.keyText, "draft")

            let certificate = CertificateImportViewModel()
            certificate.certText = "draft"
            certificate.filePicked(result)
            XCTAssertNil(certificate.errorMessage, "\(result)")
            XCTAssertEqual(certificate.certText, "draft")
        }
    }
}
