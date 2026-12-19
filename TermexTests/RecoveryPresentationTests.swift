import SSHCore
import XCTest
@testable import Termex

final class RecoveryPresentationTests: XCTestCase {
    func testStartupGuidanceLeadsWithPreservationAndMentionsReinstallLastWithWarning() {
        let guidance = StartupRecoveryContent.guidance
        XCTAssertEqual(guidance.first, StartupRecoveryContent.preservationNote)
        XCTAssertTrue(guidance[0].contains("still on this device"))
        XCTAssertFalse(guidance[0].lowercased().contains("reinstall"))
        XCTAssertFalse(guidance[1].lowercased().contains("reinstall"))
        let last = guidance.last ?? ""
        XCTAssertTrue(last.lowercased().contains("reinstall"))
        XCTAssertTrue(last.contains("removes all local data"))
        XCTAssertEqual(StartupRecoveryContent.retryTitle, "Try Again")
    }

    func testShellIntegrationRemovalFailureNamesRemovalAndDestination() {
        let message = ShellIntegrationOperation.remove.failureMessage(
            destination: "ada@example.test", rcPath: "~/.zshrc", reason: "Permission denied."
        )
        XCTAssertEqual(ShellIntegrationOperation.remove.failureTitle, "Removal Failed")
        XCTAssertTrue(message.contains("remove"))
        XCTAssertFalse(message.lowercased().contains("install"))
        XCTAssertTrue(message.contains("ada@example.test"))
        XCTAssertEqual(ShellIntegrationOperation.install.failureTitle, "Install Failed")
    }

    func testShellIntegrationSuccessNamesOperationAndDestination() {
        let removed = ShellIntegrationOperation.remove.successMessage(
            destination: "ada@example.test", rcPath: "~/.zshrc", output: "\n"
        )
        XCTAssertEqual(removed, "Removed from ~/.zshrc on ada@example.test.")
        let installed = ShellIntegrationOperation.install.successMessage(
            destination: "ada@example.test", rcPath: "~/.zshrc", output: "Done"
        )
        XCTAssertEqual(installed, "Installed in ~/.zshrc on ada@example.test. Done")
    }

    func testRemoteDestinationLabel() {
        XCTAssertEqual(RemoteDestinationLabel.text(username: "ada", hostname: "h.test", port: 22), "ada@h.test")
        XCTAssertEqual(RemoteDestinationLabel.text(username: "ada", hostname: "h.test", port: 2222), "ada@h.test:2222")
        XCTAssertEqual(RemoteDestinationLabel.text(username: "", hostname: "h.test", port: 22), "h.test")
    }

    func testCapabilityLabelsDistinguishUnavailableFromNeedsConfiguration() {
        XCTAssertEqual(AdvancedCapabilityStatus.Availability.blocked.label, "Unavailable on this device")
        XCTAssertEqual(AdvancedCapabilityStatus.Availability.needsConfiguration.label, "Needs configuration")
        let tailnet = AdvancedCapabilityCatalog.statuses().first { $0.capability == .tailnetImport }
        XCTAssertEqual(tailnet?.availability, .needsConfiguration)
    }

    func testDemoModeErrorNoLongerMentionsSubscribing() {
        let diagnostic = SSHDiagnostic.from(SSHCoreError.connectionsDisabled)
        XCTAssertEqual(diagnostic.suggestion, "Leave Demo Mode in Settings to connect.")
        XCTAssertFalse(diagnostic.summary.contains("Subscribe"))
    }

    func testSettingsNotesStateWhenChangesApplyAndWhatResetNames() {
        XCTAssertTrue(SettingsEffectNotes.connections.contains("new connections"))
        XCTAssertTrue(SettingsEffectNotes.wipeScope.contains("known hosts"))
        XCTAssertTrue(SettingsEffectNotes.resetKeeps.contains("servers"))
    }
}
