@testable import SSHCore
import XCTest

/// UI code shows `error.localizedDescription`; it must carry the error's own detail,
/// such as where an interrupted replace may have left the original file.
final class SFTPErrorDescriptionTests: XCTestCase {
    func testLocalizedDescriptionNamesPathsAndCodes() {
        let message = "Replace interrupted (channelClosed); the original file may have been moved to /d/.termex-bak-1-file"
        let error: Error = SFTPError.serverFailure(message: message)
        XCTAssertTrue(error.localizedDescription.contains(message), "server message: \(error.localizedDescription)")
        XCTAssertTrue((SFTPError.noSuchFile(path: "/etc/app.conf") as Error).localizedDescription.contains("/etc/app.conf"), "missing file path")
        XCTAssertTrue((SFTPError.permissionDenied(path: "/root/x") as Error).localizedDescription.contains("/root/x"), "permission denied path")
        XCTAssertTrue((SFTPError.unsupportedVersion(received: 6) as Error).localizedDescription.contains("6"), "unsupported version")
    }

    func testEveryCaseHasItsOwnDescription() {
        let all: [SFTPError] = [
            .invalidPacket, .oversizedPacket(length: 300_000), .unsupportedVersion(received: 4), .subsystemUnavailable, .unexpectedPacket,
            .channelClosed, .endOfFile, .noSuchFile(path: nil), .noSuchFile(path: "/a"),
            .permissionDenied(path: nil), .permissionDenied(path: "/a"), .serverFailure(message: "m"),
            .serverFailure(message: ""), .badMessage, .noConnection, .connectionLost, .operationUnsupported,
        ]
        for error in all {
            let text = (error as Error).localizedDescription
            XCTAssertFalse(text.contains("SFTPError error"), "\(error) has no description: \(text)")
            XCTAssertFalse(text.isEmpty)
        }
    }
}
