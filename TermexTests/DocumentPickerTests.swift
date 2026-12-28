import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Termex

@MainActor
final class DocumentPickerTests: XCTestCase {
    private final class Outcome {
        var picked: [URL] = []
        var cancelCount = 0
    }

    private let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data])
    private let file = URL(fileURLWithPath: "/tmp/example.key")

    private func makeCoordinator(reportingTo outcome: Outcome) -> DocumentPicker.Coordinator {
        DocumentPicker.Coordinator(onPick: { outcome.picked.append($0) }, onCancel: { outcome.cancelCount += 1 })
    }

    func testAPickedFileIsDeliveredOnce() {
        let outcome = Outcome()
        let coordinator = makeCoordinator(reportingTo: outcome)
        coordinator.documentPicker(picker, didPickDocumentsAt: [file])
        coordinator.documentPicker(picker, didPickDocumentsAt: [file])
        coordinator.documentPickerWasCancelled(picker)
        XCTAssertEqual(outcome.picked, [file])
        XCTAssertEqual(outcome.cancelCount, 0)
    }

    func testCancellingEndsThePickerOnce() {
        let outcome = Outcome()
        let coordinator = makeCoordinator(reportingTo: outcome)
        coordinator.documentPickerWasCancelled(picker)
        coordinator.documentPickerWasCancelled(picker)
        XCTAssertEqual(outcome.cancelCount, 1)
        XCTAssertTrue(outcome.picked.isEmpty)
    }

    func testAnEmptySelectionEndsThePickerLikeACancel() {
        let outcome = Outcome()
        makeCoordinator(reportingTo: outcome).documentPicker(picker, didPickDocumentsAt: [])
        XCTAssertEqual(outcome.cancelCount, 1)
        XCTAssertTrue(outcome.picked.isEmpty)
    }
}
