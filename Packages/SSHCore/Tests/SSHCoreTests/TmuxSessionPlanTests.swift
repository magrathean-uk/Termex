import XCTest
@testable import SSHCore

final class TmuxSessionPlanTests: XCTestCase {
    func testSessionNameIgnoresDisplayNameAndUsesStableEndpointSlug() {
        let id = UUID(uuidString: "12345678-90AB-CDEF-1234-567890ABCDEF")!
        let config = TmuxSessionConfig(
            id: id,
            name: "  My Fancy/Server!!  ",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: nil,
            startupCommand: nil
        )

        XCTAssertEqual(
            TmuxSessionPlan.sessionName(for: config),
            "bolyki-example-com-tmux-12345678"
        )

        let renamedConfig = TmuxSessionConfig(
            id: id,
            name: "Renamed Server",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: nil,
            startupCommand: nil
        )

        XCTAssertEqual(
            TmuxSessionPlan.sessionName(for: renamedConfig),
            TmuxSessionPlan.sessionName(for: config)
        )
    }

    func testRequirementsSummaryIncludesDirectoryAndStartupNote() {
        let config = TmuxSessionConfig(
            id: UUID(),
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: "/work/project",
            startupCommand: "make test"
        )

        XCTAssertEqual(
            TmuxSessionPlan.requirementsSummary(for: config),
            "Remote prerequisites: tmux. New sessions start in /work/project. Startup command will run on first attach."
        )
    }

    func testStartupCommandMarkerStoresCommandValueAndComparesByValue() {
        let config = TmuxSessionConfig(
            id: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: nil,
            startupCommand: "echo changed"
        )

        let script = TmuxSessionPlan.attachCommand(for: config)

        XCTAssertTrue(script.contains("startup_marker='@termexStartupCommand'"))
        XCTAssertTrue(script.contains("startup_already_ran=$(tmux show-options -t"))
        XCTAssertTrue(script.contains("if [ \"$startup_already_ran\" != \"$startup_command\" ]; then"))
        XCTAssertTrue(script.contains("tmux set-option -t"))
        XCTAssertTrue(script.contains("\"$startup_marker\" \"$startup_command\""))
        XCTAssertTrue(script.contains("startup_command='echo changed'"))
    }

    func testWorkingDirectoryScriptTreatsTildeAndMissingAsHome() {
        let baseID = UUID(uuidString: "bbbbbbbb-cccc-dddd-eeee-ffffffffffff")!
        let missingConfig = TmuxSessionConfig(
            id: baseID,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: nil,
            startupCommand: nil
        )
        let emptyConfig = TmuxSessionConfig(
            id: baseID,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: "",
            startupCommand: nil
        )
        let tildeConfig = TmuxSessionConfig(
            id: baseID,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: "~",
            startupCommand: nil
        )

        XCTAssertEqual(
            TmuxSessionPlan.prepareScript(for: missingConfig),
            TmuxSessionPlan.prepareScript(for: emptyConfig)
        )

        let tildeScript = TmuxSessionPlan.prepareScript(for: tildeConfig)
        XCTAssertTrue(tildeScript.contains("requested_dir='~'"))
        XCTAssertTrue(tildeScript.contains("case \"$requested_dir\" in"))
        XCTAssertTrue(tildeScript.contains("\"~\")"))
        XCTAssertTrue(tildeScript.contains("session_dir=\"$HOME\""))
        XCTAssertTrue(tildeScript.contains("\"~/\"*)"))
    }

    func testWorkingDirectoryScriptResolvesHomeRelativePathsInRealShell() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-tmux-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("proj/sub", isDirectory: true),
            withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }

        func resolve(_ requested: String) throws -> (status: Int32, output: String) {
            let script = TmuxSessionPlan.workingDirectorySetup(for: requested)
                + "\nprintf '%s' \"$session_dir\"\n"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        let nested = try resolve("~/proj/sub")
        XCTAssertEqual(nested.status, 0)
        XCTAssertEqual(nested.output, home.path + "/proj/sub")

        let homeOnly = try resolve("~")
        XCTAssertEqual(homeOnly.status, 0)
        XCTAssertEqual(homeOnly.output, home.path)

        let absolute = try resolve(home.path + "/proj")
        XCTAssertEqual(absolute.status, 0)
        XCTAssertEqual(absolute.output, home.path + "/proj")

        let missing = try resolve("~/does-not-exist")
        XCTAssertEqual(missing.status, 1)
        XCTAssertTrue(missing.output.contains("Working directory does not exist"))
    }

    func testAttachCommandPrintsFailureMarkerWhenTmuxAttachFails() {
        let config = TmuxSessionConfig(
            id: UUID(uuidString: "cccccccc-dddd-eeee-ffff-000000000000")!,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: nil,
            startupCommand: nil
        )

        let script = TmuxSessionPlan.attachCommand(for: config)

        XCTAssertTrue(script.contains(#"export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH""#))
        XCTAssertTrue(script.contains("termex_tmux_marker_attached=\"${termex_tmux_marker_prefix}ATTACHED__\""))
        XCTAssertTrue(script.contains("tmux set-hook -t"))
        XCTAssertTrue(script.contains(#"attach_hook="run-shell \"printf %s $termex_tmux_marker_attached > #{client_tty}; tmux set-hook -u -t bolyki-example-com-tmux-cccccccc client-attached >/dev/null 2>&1 || true\"""#))
        XCTAssertFalse(script.contains("client-attached \"run-shell \"printf"))
        XCTAssertTrue(script.contains("client-attached"))
        XCTAssertFalse(script.contains(TmuxSessionPlan.attachSuccessMarker))
        XCTAssertTrue(script.contains("tmux set-hook -u -t"))
        XCTAssertFalse(script.contains("exec tmux attach-session -t"))
        XCTAssertTrue(script.contains("tmux attach-session -t"))
        XCTAssertTrue(script.contains("tmux_status=$?"))
        XCTAssertTrue(script.contains(#"exit "$tmux_status""#))
        XCTAssertFalse(script.contains(TmuxSessionPlan.attachFailureMarker))
        XCTAssertTrue(script.contains(#"printf '\n%s\n' "$termex_tmux_marker_attach_failed""#))
        XCTAssertTrue(script.contains("printf"))
    }

    func testAttachCommandPrintsFailureMarkerWhenWorkingDirectoryIsMissing() {
        let config = TmuxSessionConfig(
            id: UUID(uuidString: "dddddddd-eeee-ffff-0000-111111111111")!,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: "/missing",
            startupCommand: nil
        )

        let script = TmuxSessionPlan.attachCommand(for: config)

        XCTAssertTrue(script.contains("ERROR: Working directory does not exist"))
        XCTAssertFalse(script.contains(TmuxAttachResult.workingDirectoryMissing.marker))
        XCTAssertTrue(script.contains(#"printf '\n%s\n' "$termex_tmux_marker_working_directory_missing""#))
    }

    func testAttachCommandPrintsFailureMarkerWhenTmuxIsUnavailable() {
        let config = TmuxSessionConfig(
            id: UUID(uuidString: "eeeeeeee-ffff-0000-1111-222222222222")!,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: nil,
            startupCommand: nil
        )

        let script = TmuxSessionPlan.attachCommand(for: config)

        XCTAssertTrue(script.contains("command -v tmux"))
        XCTAssertTrue(script.contains("tmux -V"))
        XCTAssertTrue(script.contains("grep -Eq '^tmux[[:space:]]+'"))
        XCTAssertTrue(script.contains("ERROR: tmux is required on the remote host. Install tmux and reconnect."))
        XCTAssertFalse(script.contains(TmuxAttachResult.tmuxMissing.marker))
        XCTAssertTrue(script.contains(#"printf '\n%s\n' "$termex_tmux_marker_missing""#))
    }

    func testAttachCommandPrintsFailureMarkerWhenStartupCommandFails() {
        let config = TmuxSessionConfig(
            id: UUID(uuidString: "ffffffff-0000-1111-2222-333333333333")!,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: nil,
            startupCommand: "false"
        )

        let script = TmuxSessionPlan.attachCommand(for: config)

        XCTAssertTrue(script.contains("if [ \\$? -ne 0 ]; then"))
        XCTAssertFalse(script.contains(TmuxAttachResult.startupCommandFailed.marker))
        XCTAssertTrue(script.contains("$termex_tmux_marker_startup_failed"))
    }

    func testAttachCommandDoesNotContainRawRuntimeMarkers() {
        let config = TmuxSessionConfig(
            id: UUID(uuidString: "aaaaaaaa-0000-1111-2222-333333333333")!,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            workingDirectory: "/work/project",
            startupCommand: "false"
        )

        let script = TmuxSessionPlan.attachCommand(for: config)
        let markers = [
            TmuxAttachResult.attached.marker,
            TmuxAttachResult.tmuxMissing.marker,
            TmuxAttachResult.attachFailed.marker,
            TmuxAttachResult.workingDirectoryMissing.marker,
            TmuxAttachResult.startupCommandFailed.marker
        ]

        for marker in markers {
            XCTAssertFalse(script.contains(marker), "Attach script should not echo raw marker \(marker)")
        }
    }

    func testAttachResultParsesKnownMarkers() {
        XCTAssertEqual(TmuxAttachResult.fromMarker(TmuxSessionPlan.attachSuccessMarker), .attached)
        XCTAssertEqual(TmuxAttachResult.fromMarker(TmuxAttachResult.tmuxMissing.marker), .tmuxMissing)
        XCTAssertEqual(TmuxAttachResult.fromMarker(TmuxAttachResult.workingDirectoryMissing.marker), .workingDirectoryMissing)
        XCTAssertEqual(TmuxAttachResult.fromMarker(TmuxAttachResult.startupCommandFailed.marker), .startupCommandFailed)
        XCTAssertEqual(TmuxAttachResult.fromMarker(TmuxAttachResult.attachFailed.marker), .attachFailed)
    }
}
