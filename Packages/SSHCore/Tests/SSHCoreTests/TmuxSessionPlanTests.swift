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
        XCTAssertTrue(script.contains("[ \"$termex_attach_marker\" = \"$termex_tmux_marker_created\" ]"))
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
            TmuxSessionPlan.attachCommand(for: missingConfig),
            TmuxSessionPlan.attachCommand(for: emptyConfig)
        )

        let tildeScript = TmuxSessionPlan.attachCommand(for: tildeConfig)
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
                + "\ntermex_require_session_dir\nprintf '%s' \"$session_dir\"\n"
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
        XCTAssertTrue(script.contains(#"attach_hook="run-shell \"printf %s $termex_attach_marker > #{client_tty}; tmux set-hook -u -t '#{session_id}' client-attached >/dev/null 2>&1 || true\"""#))
        XCTAssertFalse(script.contains("client-attached \"run-shell \"printf"))
        XCTAssertTrue(script.contains("client-attached"))
        XCTAssertFalse(script.contains(TmuxAttachResult.attached.marker))
        XCTAssertTrue(script.contains("tmux set-hook -u -t"))
        XCTAssertTrue(script.contains("\ntmux -u attach-session -t"))
        XCTAssertTrue(script.contains("tmux_status=$?"))
        XCTAssertTrue(script.contains(#"exit "$tmux_status""#))
        XCTAssertFalse(script.contains(TmuxAttachResult.attachFailed.marker))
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

        let typedLine = TmuxSessionPlan.shellQuoted(
            "eval 'false' || printf '\\n%s%s\\n' __TERMEX_TMUX_ STARTUP_COMMAND_FAILED__"
        )
        XCTAssertTrue(script.contains("tmux send-keys -t \"$termex_session:\" \(typedLine) C-m"))
        XCTAssertFalse(script.contains(TmuxAttachResult.startupCommandFailed.marker))
    }

    func testTerminalWithoutUTF8DoesNotForceIt() {
        var config = decisionConfig()
        config.terminalIsUTF8 = false
        XCTAssertTrue(TmuxSessionPlan.attachCommand(for: config).contains("\ntmux attach-session -t"))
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
            TmuxAttachResult.created.marker,
            TmuxAttachResult.sessionGone.marker,
            TmuxAttachResult.tmuxMissing.marker,
            TmuxAttachResult.tmuxTooOld.marker,
            TmuxClientEnd.detached.marker,
            TmuxClientEnd.sessionEnded.marker,
            TmuxAttachResult.attachFailed.marker,
            TmuxAttachResult.workingDirectoryMissing.marker,
            TmuxAttachResult.startupCommandFailed.marker
        ]

        for marker in markers {
            XCTAssertFalse(script.contains(marker), "Attach script should not echo raw marker \(marker)")
        }
    }

    // MARK: - Restore safety (#57)

    private func decisionConfig(
        username: String = "bolyki",
        hostname: String = "example.com",
        workingDirectory: String? = nil
    ) -> TmuxSessionConfig {
        TmuxSessionConfig(
            id: UUID(uuidString: "57575757-0000-1111-2222-333333333333")!,
            name: "Workspace",
            username: username,
            hostname: hostname,
            workingDirectory: workingDirectory
        )
    }

    func testScriptNeverInspectsOnlyTheFirstPane() {
        for intent in [TmuxAttachIntent.initial, .restore, .startNew] {
            let script = TmuxSessionPlan.attachCommand(for: decisionConfig(), intent: intent)
            XCTAssertTrue(script.contains("list-panes -s -t"), "must list every pane of the session")
            XCTAssertFalse(script.contains("head -n 1"))
        }
    }

    func testRestoreScriptReportsSessionGoneAndInitialDoesNot() {
        let restore = TmuxSessionPlan.attachCommand(for: decisionConfig(), intent: .restore)
        let initial = TmuxSessionPlan.attachCommand(for: decisionConfig(), intent: .initial)
        XCTAssertTrue(restore.contains(#""$termex_tmux_marker_session_gone""#))
        XCTAssertFalse(initial.contains(#""$termex_tmux_marker_session_gone""#))
        XCTAssertFalse(restore.contains("tmux kill-session"), "restore must never kill a session")
        XCTAssertTrue(initial.contains("tmux kill-session"))
    }

    func testScriptLooksForEarlierSessionByIDSuffixBeforeCreatingOne() throws {
        for intent in [TmuxAttachIntent.initial, .restore, .startNew] {
            let script = TmuxSessionPlan.attachCommand(for: decisionConfig(), intent: intent)
            XCTAssertTrue(script.contains("grep -e '-57575757$'"))
            let rename = try XCTUnwrap(script.range(of: "tmux rename-session"))
            let create = try XCTUnwrap(script.range(of: "tmux new-session"))
            XCTAssertLessThan(rename.lowerBound, create.lowerBound)
        }
    }

    // MARK: Real tmux

    private final class TmuxSandbox: @unchecked Sendable {
        let dir: String
        let tmux: String

        init?() {
            guard let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init),
                  let found = (path + ["/opt/homebrew/bin", "/usr/local/bin"])
                    .map({ $0 + "/tmux" })
                    .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            else { return nil }
            tmux = found
            // Short path: unix socket paths are limited to ~104 bytes.
            dir = "/tmp/tmx-" + String(UUID().uuidString.prefix(8))
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }

        var environment: [String: String] {
            var env = ProcessInfo.processInfo.environment
            env["TMUX_TMPDIR"] = dir
            env["PATH"] = (URL(fileURLWithPath: tmux).deletingLastPathComponent().path) + ":/usr/bin:/bin"
            env["SHELL"] = "/bin/sh"
            env["HOME"] = dir
            env.removeValue(forKey: "TMUX")
            return env
        }

        @discardableResult
        func run(_ executable: String, _ args: [String]) -> (status: Int32, out: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return (-1, "\(error)") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        @discardableResult
        func tmuxRun(_ args: String...) -> (status: Int32, out: String) { run(tmux, args) }

        func script(_ body: String) -> (status: Int32, out: String) { run("/bin/sh", ["-c", body]) }

        func hasSession(_ name: String) -> Bool { tmuxRun("has-session", "-t", name).status == 0 }

        func paneDeadFlags(_ name: String) -> [String] {
            tmuxRun("list-panes", "-s", "-t", name, "-F", "#{pane_dead}").out
                .split(separator: "\n").map(String.init)
        }

        /// The visible text, with lines that tmux wrapped joined again.
        func paneText(_ name: String) -> String { tmuxRun("capture-pane", "-p", "-J", "-t", name).out }

        func waitUntil(_ condition: () -> Bool) -> Bool {
            for _ in 0..<100 {
                if condition() { return true }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return false
        }

        /// Kills the shell of each listed pane id; with remain-on-exit the pane stays, dead.
        func killPaneProcess(session: String, paneIndexes: [Int], window: String? = nil) {
            let target = window.map { "\(session):\($0)" } ?? session
            let pids = tmuxRun("list-panes", "-t", target, "-F", "#{pane_index} #{pane_pid}").out
                .split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
            for row in pids where row.count == 2 {
                if let index = Int(row[0]), paneIndexes.contains(index) {
                    run("/bin/kill", [row[1]])
                }
            }
        }

        func tearDown() {
            tmuxRun("kill-server")
            try? FileManager.default.removeItem(atPath: dir)
        }
    }

    private func makeSandbox() throws -> TmuxSandbox {
        guard let sandbox = TmuxSandbox() else { throw XCTSkip("tmux is not installed") }
        addTeardownBlock { sandbox.tearDown() }
        return sandbox
    }

    /// Session with two panes in one window; pane 0 dead, pane 1 live.
    private func makeSplitSession(_ sandbox: TmuxSandbox, name: String) throws {
        XCTAssertEqual(sandbox.tmuxRun("new-session", "-d", "-s", name, "-x", "80", "-y", "24", "sleep 600").status, 0)
        sandbox.tmuxRun("set-option", "-t", name, "remain-on-exit", "on")
        XCTAssertEqual(sandbox.tmuxRun("split-window", "-t", name, "sleep 600").status, 0)
        sandbox.killPaneProcess(session: name, paneIndexes: [0])
        XCTAssertTrue(sandbox.waitUntil { sandbox.paneDeadFlags(name).first == "1" })
        XCTAssertEqual(sandbox.paneDeadFlags(name), ["1", "0"])
    }

    private func probe(
        _ sandbox: TmuxSandbox,
        _ intent: TmuxAttachIntent,
        config: TmuxSessionConfig? = nil
    ) -> (status: Int32, out: String) {
        sandbox.script(TmuxSessionPlan.decisionProbeScript(for: config ?? decisionConfig(), intent: intent))
    }

    private func sessionNames(_ sandbox: TmuxSandbox) -> Set<String> {
        Set(sandbox.tmuxRun("list-sessions", "-F", "#{session_name}").out.split(separator: "\n").map(String.init))
    }

    /// Session with one pane, which is dead when `dead` is set.
    private func makeSinglePaneSession(_ sandbox: TmuxSandbox, name: String, dead: Bool = false) {
        XCTAssertEqual(sandbox.tmuxRun("new-session", "-d", "-s", name, "-x", "80", "-y", "24", "sleep 600").status, 0)
        guard dead else { return }
        sandbox.tmuxRun("set-option", "-t", name, "remain-on-exit", "on")
        sandbox.killPaneProcess(session: name, paneIndexes: [0])
        XCTAssertTrue(sandbox.waitUntil { sandbox.paneDeadFlags(name) == ["1"] })
    }

    /// Editing the host or user name must reach the session that is already running.
    func testRealTmuxKeepsRunningSessionAfterHostOrUserNameEdit() throws {
        let sandbox = try makeSandbox()
        let original = TmuxSessionPlan.sessionName(for: decisionConfig())
        makeSinglePaneSession(sandbox, name: original)
        let pid = sandbox.tmuxRun("list-panes", "-s", "-t", original, "-F", "#{pane_pid}").out

        let edits = [
            decisionConfig(hostname: "192.0.2.10"),
            decisionConfig(username: "corrected", hostname: "192.0.2.10"),
            decisionConfig(hostname: "a-much-longer-host-name.internal.example.com"),
        ]
        for intent in [TmuxAttachIntent.restore, .initial, .startNew] {
            for edited in edits {
                let name = TmuxSessionPlan.sessionName(for: edited)
                XCTAssertFalse(sandbox.hasSession(name), "the edit must change the session name")

                let result = probe(sandbox, intent, config: edited)
                XCTAssertEqual(result.status, 0, result.out)
                XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), "\(intent): \(result.out)")
                XCTAssertEqual(sessionNames(sandbox), [name], "no second session may be left behind")
                XCTAssertEqual(sandbox.tmuxRun("list-panes", "-s", "-t", name, "-F", "#{pane_pid}").out, pid)
            }
        }
    }

    /// Released versions gave the session of a Mosh connection a name of its own.
    func testRealTmuxAdoptsTheSessionOfAnEarlierMoshConnection() throws {
        let legacy = "termex_575757570000"
        for intent in [TmuxAttachIntent.initial, .restore] {
            let sandbox = try makeSandbox()
            makeSinglePaneSession(sandbox, name: legacy)
            let result = probe(sandbox, intent)
            XCTAssertEqual(result.status, 0, result.out)
            XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), result.out)
            XCTAssertEqual(sessionNames(sandbox), [legacy])
        }

        // A session with the present name goes first.
        let sandbox = try makeSandbox()
        let current = TmuxSessionPlan.sessionName(for: decisionConfig())
        makeSinglePaneSession(sandbox, name: legacy)
        makeSinglePaneSession(sandbox, name: current)
        XCTAssertEqual(probe(sandbox, .restore).status, 0)
        let owner = sandbox.tmuxRun("show-options", "-t", current, "-v", "@termexServerID").out
        XCTAssertEqual(owner.trimmingCharacters(in: .whitespacesAndNewlines), decisionConfig().id.uuidString.lowercased())
    }

    /// A login shell can stop at the first failed command. Finding no earlier session is not one.
    func testRealTmuxCreatesSessionInAShellThatStopsOnErrors() throws {
        let sandbox = try makeSandbox()
        let script = TmuxSessionPlan.decisionProbeScript(for: decisionConfig(), intent: .initial)
        let result = sandbox.run("/bin/bash", ["-c", "set -eo pipefail\n" + script])
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.created.marker), result.out)
    }

    func testRealTmuxHostEditPicksLatestLiveSessionAndLeavesOthersAlone() throws {
        let sandbox = try makeSandbox()
        let older = TmuxSessionPlan.sessionName(for: decisionConfig(hostname: "older.example.com"))
        let newer = TmuxSessionPlan.sessionName(for: decisionConfig(hostname: "newer.example.com"))
        let dead = TmuxSessionPlan.sessionName(for: decisionConfig(hostname: "dead.example.com"))
        let otherServer = "bolyki-example-com-tmux-58585858"
        makeSinglePaneSession(sandbox, name: older)
        // tmux records session activity in whole seconds.
        Thread.sleep(forTimeInterval: 1.1)
        makeSinglePaneSession(sandbox, name: newer)
        Thread.sleep(forTimeInterval: 1.1)
        makeSinglePaneSession(sandbox, name: dead, dead: true)
        makeSinglePaneSession(sandbox, name: otherServer)

        let result = probe(sandbox, .restore)
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), result.out)
        let current = TmuxSessionPlan.sessionName(for: decisionConfig())
        XCTAssertEqual(sessionNames(sandbox), [older, current, dead, otherServer])
        XCTAssertEqual(sandbox.paneDeadFlags(current), ["0"])
    }

    func testRealTmuxRestoreAfterHostEditStillReportsGoneWhenEveryPaneIsDead() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())
        makeSinglePaneSession(sandbox, name: name, dead: true)

        let edited = decisionConfig(hostname: "192.0.2.10")
        let result = probe(sandbox, .restore, config: edited)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.sessionGone.marker), result.out)
        XCTAssertEqual(sessionNames(sandbox).count, 1, "restore must neither kill nor create a session")
        XCTAssertEqual(sandbox.paneDeadFlags(name), ["1"])
    }

    func testRealTmuxKeepsSessionWhenFirstPaneDeadButAnotherLiveOnRestoreAndInitial() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())
        try makeSplitSession(sandbox, name: name)

        for intent in [TmuxAttachIntent.restore, .initial, .startNew] {
            let result = probe(sandbox, intent)
            XCTAssertEqual(result.status, 0, result.out)
            XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), "\(intent): \(result.out)")
            XCTAssertFalse(result.out.contains(TmuxAttachResult.created.marker))
            XCTAssertEqual(sandbox.paneDeadFlags(name), ["1", "0"], "live pane was lost for \(intent)")
        }
    }

    func testRealTmuxKeepsSessionWhenLivePaneIsInAnotherWindow() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())
        XCTAssertEqual(sandbox.tmuxRun("new-session", "-d", "-s", name, "-x", "80", "-y", "24", "sleep 600").status, 0)
        sandbox.tmuxRun("set-option", "-t", name, "remain-on-exit", "on")
        XCTAssertEqual(sandbox.tmuxRun("new-window", "-t", name, "sleep 600").status, 0)
        // Make window 0 (and its only pane) dead, then select it so it is the current window.
        sandbox.killPaneProcess(session: name, paneIndexes: [0], window: "0")
        XCTAssertTrue(sandbox.waitUntil { sandbox.paneDeadFlags(name).sorted() == ["0", "1"] })
        sandbox.tmuxRun("select-window", "-t", "\(name):0")

        let result = probe(sandbox, .initial)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), result.out)
        XCTAssertEqual(sandbox.paneDeadFlags(name).sorted(), ["0", "1"])
    }

    func testRealTmuxRestoreWithEveryPaneDeadReportsGoneAndKeepsSession() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())
        try makeSplitSession(sandbox, name: name)
        sandbox.killPaneProcess(session: name, paneIndexes: [1])
        XCTAssertTrue(sandbox.waitUntil { sandbox.paneDeadFlags(name) == ["1", "1"] })

        let result = probe(sandbox, .restore)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.sessionGone.marker), result.out)
        XCTAssertFalse(result.out.contains(TmuxAttachResult.created.marker))
        XCTAssertTrue(sandbox.hasSession(name), "restore must not kill or replace the session")
        XCTAssertEqual(sandbox.paneDeadFlags(name), ["1", "1"])
    }

    func testRealTmuxRestoreWithMissingSessionReportsGoneAndCreatesNothing() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())

        let result = probe(sandbox, .restore)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.sessionGone.marker), result.out)
        XCTAssertFalse(sandbox.hasSession(name))

        // Same with another session present on the server.
        sandbox.tmuxRun("new-session", "-d", "-s", "unrelated", "sleep 600")
        let again = probe(sandbox, .restore)
        XCTAssertTrue(again.out.contains(TmuxAttachResult.sessionGone.marker), again.out)
        XCTAssertFalse(sandbox.hasSession(name))
    }

    func testRealTmuxInitialConnectCreatesMissingSessionAndReportsCreated() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())

        let result = probe(sandbox, .initial)
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.created.marker), result.out)
        XCTAssertFalse(result.out.contains(TmuxAttachResult.attached.marker))
        XCTAssertTrue(sandbox.hasSession(name))

        // A second initial decision now finds a live session.
        let second = probe(sandbox, .initial)
        XCTAssertTrue(second.out.contains(TmuxAttachResult.attached.marker), second.out)
    }

    func testRealTmuxInitialConnectReplacesAllDeadSessionAndReportsCreated() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())
        try makeSplitSession(sandbox, name: name)
        sandbox.killPaneProcess(session: name, paneIndexes: [1])
        XCTAssertTrue(sandbox.waitUntil { sandbox.paneDeadFlags(name) == ["1", "1"] })

        let result = probe(sandbox, .initial)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.created.marker), result.out)
        XCTAssertEqual(sandbox.paneDeadFlags(name), ["0"])
    }

    func testRealTmuxStartNewAfterGoneCreatesSession() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())
        XCTAssertTrue(probe(sandbox, .restore).out.contains(TmuxAttachResult.sessionGone.marker))
        let result = probe(sandbox, .startNew)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.created.marker), result.out)
        XCTAssertTrue(sandbox.hasSession(name))
    }

    // MARK: Missing start directory

    func testRealTmuxReattachesToLiveSessionWhenStartDirectoryIsMissing() throws {
        let sandbox = try makeSandbox()
        let config = decisionConfig(workingDirectory: "~/does-not-exist")
        let name = TmuxSessionPlan.sessionName(for: config)
        XCTAssertEqual(sandbox.tmuxRun("new-session", "-d", "-s", name, "sleep 600").status, 0)

        for intent in [TmuxAttachIntent.restore, .initial] {
            let result = sandbox.script(TmuxSessionPlan.decisionProbeScript(for: config, intent: intent))
            XCTAssertEqual(result.status, 0, result.out)
            XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), "\(intent): \(result.out)")
        }
    }

    func testRealTmuxMissingStartDirectoryKeepsFinishedSessionAndCreatesNothing() throws {
        let sandbox = try makeSandbox()
        let config = decisionConfig(workingDirectory: "~/does-not-exist")
        let name = TmuxSessionPlan.sessionName(for: config)

        let missing = sandbox.script(TmuxSessionPlan.decisionProbeScript(for: config, intent: .initial))
        XCTAssertNotEqual(missing.status, 0)
        XCTAssertTrue(missing.out.contains("Working directory does not exist"), missing.out)
        XCTAssertFalse(sandbox.hasSession(name))

        try makeSplitSession(sandbox, name: name)
        sandbox.killPaneProcess(session: name, paneIndexes: [1])
        XCTAssertTrue(sandbox.waitUntil { sandbox.paneDeadFlags(name) == ["1", "1"] })

        let finished = sandbox.script(TmuxSessionPlan.decisionProbeScript(for: config, intent: .initial))
        XCTAssertNotEqual(finished.status, 0)
        XCTAssertTrue(finished.out.contains("Working directory does not exist"), finished.out)
        XCTAssertEqual(sandbox.paneDeadFlags(name), ["1", "1"], "the finished panes were lost for nothing")
    }

    // MARK: Finding the session

    /// Renaming a session in tmux must not make it look finished, whatever else is there.
    func testRealTmuxFindsSessionTheUserRenamed() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())
        XCTAssertTrue(probe(sandbox, .initial).out.contains(TmuxAttachResult.created.marker))
        XCTAssertEqual(sandbox.tmuxRun("rename-session", "-t", name, "my work").status, 0)
        // Its name only begins like the generated one.
        makeSinglePaneSession(sandbox, name: name + "-notes")

        for intent in [TmuxAttachIntent.restore, .initial, .startNew] {
            let result = probe(sandbox, intent, config: decisionConfig(hostname: "192.0.2.10"))
            XCTAssertEqual(result.status, 0, result.out)
            XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), "\(intent): \(result.out)")
            XCTAssertEqual(sessionNames(sandbox), ["my work", name + "-notes"])
        }
    }

    func testRealTmuxIgnoresSessionWhoseNameOnlyBeginsLikeTheGeneratedOne() throws {
        let sandbox = try makeSandbox()
        let other = TmuxSessionPlan.sessionName(for: decisionConfig()) + "-notes"
        makeSinglePaneSession(sandbox, name: other, dead: true)

        XCTAssertTrue(probe(sandbox, .restore).out.contains(TmuxAttachResult.sessionGone.marker))
        XCTAssertTrue(probe(sandbox, .initial).out.contains(TmuxAttachResult.created.marker))
        XCTAssertTrue(sandbox.hasSession(other), "a session of the user was replaced")
    }

    /// An error of tmux itself says nothing about the session.
    func testOtherTmuxErrorIsNotReportedAsAFinishedSession() throws {
        let sandbox = try makeSandbox()
        let brokenTmux = "tmux() { echo 'protocol version mismatch (client 8, server 7)' >&2; return 1; }\n"
        for intent in [TmuxAttachIntent.restore, .initial] {
            let result = sandbox.script(
                brokenTmux + TmuxSessionPlan.decisionProbeScript(for: decisionConfig(), intent: intent)
            )
            XCTAssertNotEqual(result.status, 0)
            XCTAssertTrue(result.out.contains("protocol version mismatch"), result.out)
            XCTAssertTrue(result.out.contains(TmuxAttachResult.attachFailed.marker), result.out)
            XCTAssertFalse(result.out.contains(TmuxAttachResult.sessionGone.marker), result.out)
        }
    }

    /// The script does not run in a login shell, so it has to look where the login shell would.
    func testRealTmuxFindsSessionBehindASocketDirectoryOfTheLoginShell() throws {
        let sandbox = try makeSandbox()
        makeSinglePaneSession(sandbox, name: TmuxSessionPlan.sessionName(for: decisionConfig()))
        try "echo noise\nexport TMUX_TMPDIR='\(sandbox.dir)'\n"
            .write(toFile: sandbox.dir + "/.profile", atomically: true, encoding: .utf8)
        let elsewhere = sandbox.dir + "/elsewhere"
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)

        let result = sandbox.script(
            "TMUX_TMPDIR='\(elsewhere)'\n"
                + TmuxSessionPlan.decisionProbeScript(for: decisionConfig(), intent: .restore)
        )
        XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), result.out)
    }

    /// Many accounts set it only for interactive shells.
    func testRealTmuxFindsSessionBehindASocketDirectoryOfTheInteractiveShell() throws {
        let sandbox = try makeSandbox()
        makeSinglePaneSession(sandbox, name: TmuxSessionPlan.sessionName(for: decisionConfig()))
        let start = "case $- in *i*) ;; *) return ;; esac\nexport TMUX_TMPDIR='\(sandbox.dir)'\n"
        for (file, text) in [(".zshrc", start), (".bashrc", start), (".profile", ". \"$HOME/.bashrc\"\n")] {
            try text.write(toFile: sandbox.dir + "/" + file, atomically: true, encoding: .utf8)
        }
        let elsewhere = sandbox.dir + "/elsewhere"
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)

        for shell in ["/bin/bash", "/bin/zsh"] where FileManager.default.isExecutableFile(atPath: shell) {
            let result = sandbox.script(
                "SHELL=\(shell) TMUX_TMPDIR='\(elsewhere)'\nexport SHELL\n"
                    + TmuxSessionPlan.decisionProbeScript(for: decisionConfig(), intent: .restore)
            )
            XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), "\(shell): \(result.out)")
        }
    }

    func testOldTmuxIsReportedBeforeAnythingIsCreated() throws {
        let sandbox = try makeSandbox()
        func run(version: String) -> String {
            sandbox.script(
                "tmux() { [ \"$1\" = -V ] && echo '\(version)' && return; echo \"called $1\"; return 1; }\n"
                    + TmuxSessionPlan.attachCommand(for: decisionConfig())
            ).out
        }
        for version in ["tmux 1.8", "tmux 2.0", "tmux 2.1", "tmux 2.1a"] {
            let out = run(version: version)
            XCTAssertTrue(out.contains(TmuxAttachResult.tmuxTooOld.marker), "\(version): \(out)")
            XCTAssertFalse(out.contains("called"), out)
        }
        for version in ["tmux 2.2", "tmux 2.9a", "tmux 3.4", "tmux 3.10", "tmux next-3.6", "tmux master"] {
            let out = run(version: version)
            XCTAssertFalse(out.contains(TmuxAttachResult.tmuxTooOld.marker), "\(version): \(out)")
            XCTAssertTrue(out.contains("called list-panes"), out)
        }
    }

    // MARK: Startup environment

    /// Another session keeps the tmux server running, so an export would reach nobody.
    func testRealTmuxGivesTheEnvironmentToEveryWindowOfTheNewSessionOnly() throws {
        let sandbox = try makeSandbox()
        let unrelated = sandbox.tmuxRun("new-session", "-d", "-s", "unrelated", "sleep 600")
        XCTAssertEqual(unrelated.status, 0, unrelated.out)
        var config = decisionConfig()
        config.environment = ["EXAMPLE_PLAIN": "it's $HOME; 100%", "EXAMPLE_END": "a;", "EXAMPLE_DASH": "-n"]
        let name = TmuxSessionPlan.sessionName(for: config)

        let result = probe(sandbox, .initial, config: config)
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.created.marker), result.out)
        let first = sandbox.tmuxRun("list-windows", "-t", name, "-F", "#{window_id}")
        XCTAssertEqual(first.status, 0, first.out)
        XCTAssertEqual(first.out.split(separator: "\n").count, 1)
        let second = sandbox.tmuxRun("new-window", "-t", name)
        XCTAssertEqual(second.status, 0, second.out)
        let list = sandbox.tmuxRun("list-windows", "-t", name, "-F", "#{window_id}")
        XCTAssertEqual(list.status, 0, list.out)
        let windows = list.out.split(separator: "\n").map(String.init)
        XCTAssertEqual(Set(windows).count, 2, list.out)

        for window in windows {
            let sent = sandbox.tmuxRun("send-keys", "-t", window, #"echo "<$EXAMPLE_PLAIN|$EXAMPLE_END|$EXAMPLE_DASH>""#, "C-m")
            XCTAssertEqual(sent.status, 0, sent.out)
            XCTAssertTrue(
                sandbox.waitUntil { sandbox.paneText(window).contains("<it's $HOME; 100%|a;|-n>") },
                sandbox.paneText(window)
            )
        }
        let globalEnvironment = sandbox.tmuxRun("show-environment", "-g")
        XCTAssertEqual(globalEnvironment.status, 0, globalEnvironment.out)
        XCTAssertFalse(globalEnvironment.out.contains("EXAMPLE_"), "every later session would get the values")
        let unrelatedEnvironment = sandbox.tmuxRun("show-environment", "-t", "unrelated")
        XCTAssertEqual(unrelatedEnvironment.status, 0, unrelatedEnvironment.out)
        XCTAssertFalse(unrelatedEnvironment.out.contains("EXAMPLE_"))
    }

    // MARK: Loader

    private func loaderTerminal(_ sandbox: TmuxSandbox, shell: String = "/bin/sh") -> TestTerminal {
        let terminal = TestTerminal(
            [shell, "-c", TmuxSessionPlan.loaderCommand],
            tmux: sandbox.tmux,
            directory: sandbox.dir,
            run: { sandbox.run($0, $1) }
        )
        XCTAssertTrue(terminal.shows(TmuxSessionPlan.scriptReadyMarker), "\(shell): \(terminal.text)")
        return terminal
    }

    private func attachedClientCount(_ sandbox: TmuxSandbox) -> Int {
        let clients = sandbox.tmuxRun("list-clients", "-F", "client")
        return clients.status == 0 ? clients.out.split(separator: "\n").count : 0
    }

    func testLoaderIsOneLineThatEveryLoginShellAccepts() throws {
        let command = TmuxSessionPlan.loaderCommand
        XCTAssertFalse(command.contains("!"))
        XCTAssertFalse(command.contains("\n"))
        XCTAssertFalse(command.contains(#"\\"#))
        XCTAssertEqual(command.filter { $0 == "'" }.count, 2)
        XCTAssertFalse(command.contains(TmuxSessionPlan.scriptReadyMarker), "an echo would look like the answer")

        let sandbox = try makeSandbox()
        let text = "it's! 100% \\n $HOME `x` \"q\" é\t."
        let result = sandbox.dir + "/result"
        let script = "printf '%s' \(TmuxSessionPlan.shellQuoted(text)) > '\(result)'\nexit 7"
        let shells = ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/csh", "/bin/tcsh", "/usr/bin/fish", "/opt/homebrew/bin/fish"]
        for shell in shells where FileManager.default.isExecutableFile(atPath: shell) {
            try? FileManager.default.removeItem(atPath: result)
            let terminal = loaderTerminal(sandbox, shell: shell)
            terminal.type(TmuxSessionPlan.scriptInput(for: script))
            XCTAssertEqual(terminal.exitStatus(), 7, "\(shell): \(terminal.text)")
            XCTAssertEqual(try String(contentsOfFile: result, encoding: .utf8), text, shell)
            XCTAssertFalse(terminal.text.contains("printf"), "the script was echoed: \(terminal.text)")
            terminal.close()
        }
    }

    func testScriptInputFitsTheLineLimitOfATerminal() {
        var config = decisionConfig()
        config.startupCommand = String(repeating: "é'!\n.", count: 400)
        let input = TmuxSessionPlan.scriptInput(for: TmuxSessionPlan.attachCommand(for: config))
        let lines = input.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines.suffix(2), [".", ""])
        XCTAssertEqual(lines.filter { $0 == "." }.count, 1, "the script would run before it is complete")
        XCTAssertTrue(lines.allSatisfy { $0.utf8.count < 255 && $0.allSatisfy(\.isASCII) })
    }

    func testRealTmuxDetachEndsTheTerminalNormally() throws {
        let sandbox = try makeSandbox()
        let name = TmuxSessionPlan.sessionName(for: decisionConfig())

        for intent in [TmuxAttachIntent.initial, .restore] {
            let terminal = loaderTerminal(sandbox)
            defer { terminal.close() }
            terminal.type(TmuxSessionPlan.scriptInput(for: TmuxSessionPlan.attachCommand(for: decisionConfig(), intent: intent)))
            XCTAssertTrue(terminal.waits { attachedClientCount(sandbox) == 1 }, terminal.text)
            // Let the client draw before the key arrives.
            Thread.sleep(forTimeInterval: 0.5)
            // paste-buffer on tmux 3.8 delivers Ctrl-B as the two characters ^B, which the client types into the pane.
            terminal.press("C-b", "d")
            XCTAssertEqual(terminal.exitStatus(), 0, terminal.text)
            XCTAssertTrue(terminal.text.contains(TmuxClientEnd.detached.marker), terminal.text)
            XCTAssertTrue(sandbox.hasSession(name))
        }

        let terminal = loaderTerminal(sandbox)
        defer { terminal.close() }
        terminal.type(TmuxSessionPlan.scriptInput(for: TmuxSessionPlan.attachCommand(for: decisionConfig(), intent: .restore)))
        XCTAssertTrue(terminal.waits { attachedClientCount(sandbox) == 1 }, terminal.text)
        Thread.sleep(forTimeInterval: 0.5)
        sandbox.tmuxRun("kill-session", "-t", name)
        XCTAssertEqual(terminal.exitStatus(), 0, terminal.text)
        XCTAssertTrue(terminal.text.contains(TmuxClientEnd.sessionEnded.marker), terminal.text)
    }

    /// The start files of an account can put the typed loader into a tmux session of its own.
    func testAttachInsideAnotherTmuxSessionStopsWithoutTouchingIt() throws {
        let sandbox = try makeSandbox()
        makeSinglePaneSession(sandbox, name: "mine")
        let result = sandbox.script("TMUX=/example,1,0\n" + TmuxSessionPlan.attachCommand(for: decisionConfig()))
        XCTAssertTrue(result.out.contains(TmuxAttachResult.attachFailed.marker), result.out)
        XCTAssertEqual(sessionNames(sandbox), ["mine"])
    }

    // MARK: Session that cannot be created

    /// `tmux new-session` that fails, or that fails although the session is there
    /// because another device made it at the same moment.
    private func probeWithFailingNewSession(_ sandbox: TmuxSandbox, sessionAppears: Bool) -> (status: Int32, out: String) {
        let create = sessionAppears ? "command tmux \"$@\";" : ""
        let failingTmux = """
        tmux() {
            case "$1" in
                new-session) \(create) return 1 ;;
                *) command tmux "$@" ;;
            esac
        }

        """
        return sandbox.script(
            failingTmux + TmuxSessionPlan.decisionProbeScript(for: decisionConfig(), intent: .initial)
        )
    }

    func testRealTmuxReportsAttachFailedWhenSessionCannotBeCreated() throws {
        let sandbox = try makeSandbox()
        let result = probeWithFailingNewSession(sandbox, sessionAppears: false)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.attachFailed.marker), result.out)
        XCTAssertFalse(result.out.contains(TmuxAttachResult.created.marker), result.out)
    }

    func testRealTmuxAttachesWhenAnotherDeviceCreatedTheSessionFirst() throws {
        let sandbox = try makeSandbox()
        let result = probeWithFailingNewSession(sandbox, sessionAppears: true)
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), result.out)
        XCTAssertFalse(result.out.contains(TmuxAttachResult.attachFailed.marker), result.out)
    }

    // MARK: Startup keys (#47)

    private func startupConfig(_ command: String) -> TmuxSessionConfig {
        TmuxSessionConfig(
            id: UUID(uuidString: "57575757-0000-1111-2222-333333333333")!,
            name: "Workspace",
            username: "bolyki",
            hostname: "example.com",
            startupCommand: command
        )
    }

    /// An existing session whose pane runs a foreground program (`cat`) must
    /// not receive the startup command as input, even with no stored marker.
    func testRealTmuxStartupKeysNeverReachForegroundProgramInExistingSession() throws {
        let sandbox = try makeSandbox()
        let config = startupConfig("echo STARTUP_RAN")
        let name = TmuxSessionPlan.sessionName(for: config)
        XCTAssertEqual(sandbox.tmuxRun("new-session", "-d", "-s", name, "-x", "80", "-y", "24", "cat").status, 0)
        Thread.sleep(forTimeInterval: 0.3)

        let result = sandbox.script(TmuxSessionPlan.startupProbeScript(for: config, intent: .initial))
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.attached.marker), result.out)
        Thread.sleep(forTimeInterval: 0.5)
        let pane = sandbox.tmuxRun("capture-pane", "-p", "-t", name).out
        XCTAssertFalse(pane.contains("STARTUP_RAN"), "keys reached the foreground program: \(pane)")
        XCTAssertFalse(sandbox.tmuxRun("show-options", "-t", name, "-v", "@termexStartupCommand").out.contains("STARTUP_RAN"),
                       "an unsent command must not be recorded as run")
    }

    /// A freshly created session still gets its startup command, once.
    func testRealTmuxStartupCommandRunsInFreshlyCreatedSession() throws {
        let sandbox = try makeSandbox()
        let config = startupConfig("echo STARTUP_RAN")
        let name = TmuxSessionPlan.sessionName(for: config)

        let result = sandbox.script(TmuxSessionPlan.startupProbeScript(for: config, intent: .initial))
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(result.out.contains(TmuxAttachResult.created.marker), result.out)
        func verifyAfterPrompt(_ marker: String) {
            let sent = sandbox.tmuxRun("send-keys", "-t", name, "echo \(marker)", "C-m")
            XCTAssertEqual(sent.status, 0, sent.out)
            func lines() -> [String] {
                sandbox.paneText(name).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            }
            XCTAssertTrue(sandbox.waitUntil { lines().contains(marker) }, sandbox.paneText(name))
            XCTAssertEqual(lines().filter { $0 == "STARTUP_RAN" }.count, 1, sandbox.paneText(name))
            XCTAssertFalse(lines().contains(TmuxAttachResult.startupCommandFailed.marker), sandbox.paneText(name))
        }
        verifyAfterPrompt("STARTUP_CHECK_COMPLETE")
        let recorded = sandbox.tmuxRun("show-options", "-t", name, "-v", "@termexStartupCommand")
        XCTAssertEqual(recorded.status, 0, recorded.out)
        XCTAssertEqual(recorded.out.trimmingCharacters(in: .newlines), "echo STARTUP_RAN")

        let restore = sandbox.script(TmuxSessionPlan.startupProbeScript(for: config, intent: .restore))
        XCTAssertEqual(restore.status, 0, restore.out)
        XCTAssertTrue(restore.out.contains(TmuxAttachResult.attached.marker), restore.out)
        verifyAfterPrompt("STARTUP_RESTORE_CHECK_COMPLETE")
        XCTAssertEqual(sandbox.tmuxRun("show-options", "-t", name, "-v", "@termexStartupCommand").out, recorded.out)
    }

    func testRealTmuxFailedStartupCommandPrintsMarker() throws {
        let sandbox = try makeSandbox()
        let config = startupConfig("# two lines, the last one fails\nfalse")
        let name = TmuxSessionPlan.sessionName(for: config)

        let result = sandbox.script(TmuxSessionPlan.startupProbeScript(for: config, intent: .initial))
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(sandbox.waitUntil {
            sandbox.paneText(name).contains(TmuxAttachResult.startupCommandFailed.marker)
        })
    }

    /// A startup command that reads its terminal must not receive anything else as input.
    func testRealTmuxStartupProgramReceivesNoExtraInput() throws {
        let sandbox = try makeSandbox()
        let typed = sandbox.dir + "/typed"
        let config = startupConfig("cat > '\(typed)'")
        let name = TmuxSessionPlan.sessionName(for: config)

        let result = sandbox.script(TmuxSessionPlan.startupProbeScript(for: config, intent: .initial))
        XCTAssertEqual(result.status, 0, result.out)
        XCTAssertTrue(sandbox.waitUntil { FileManager.default.fileExists(atPath: typed) })
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try String(contentsOfFile: typed, encoding: .utf8), "")
        XCTAssertFalse(sandbox.paneText(name).contains(TmuxAttachResult.startupCommandFailed.marker))
    }
}

/// A program on a terminal, as an SSH server starts it for an exec request with a terminal.
/// The terminal is a pane of a second tmux server, so its screen can be read back.
private final class TestTerminal {
    private let run: (String, [String]) -> (status: Int32, out: String)
    private let tmux: String
    private let inputPath: String
    private let statusPath: String

    init(
        _ command: [String],
        tmux: String,
        directory: String,
        run: @escaping (String, [String]) -> (status: Int32, out: String)
    ) {
        self.run = run
        self.tmux = tmux
        inputPath = directory + "/terminal-input"
        statusPath = directory + "/terminal-status"
        try? FileManager.default.removeItem(atPath: statusPath)
        // Not `pane_dead_status`: some builds of tmux lose it now and then.
        let program = (["/usr/bin/env", "-u", "TMUX"] + command).map(TmuxSessionPlan.shellQuoted).joined(separator: " ")
            + "; echo $? > \(TmuxSessionPlan.shellQuoted(statusPath))"
        close()
        outer("new-session", "-d", "-x", "250", "-y", "50", "sleep 60")
        outer("set-option", "-g", "remain-on-exit", "on")
        outer("respawn-pane", "-k", program)
    }

    @discardableResult
    private func outer(_ arguments: String...) -> String {
        run(tmux, ["-L", "terminal", "-f", "/dev/null"] + arguments).out
    }

    var text: String { outer("capture-pane", "-p", "-J", "-S", "-") }

    func type(_ text: String) {
        try? text.write(toFile: inputPath, atomically: true, encoding: .utf8)
        outer("load-buffer", inputPath)
        outer("paste-buffer", "-d", "-r")
    }

    func press(_ keys: String...) {
        run(tmux, ["-L", "terminal", "-f", "/dev/null", "send-keys"] + keys)
    }

    func waits(_ condition: () -> Bool) -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    func shows(_ expected: String) -> Bool { waits { text.contains(expected) } }

    /// nil when the program is still running after a few seconds.
    func exitStatus() -> Int32? {
        var status: Int32?
        _ = waits {
            let text = try? String(contentsOfFile: statusPath, encoding: .utf8)
            status = text.flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return status != nil
        }
        return status
    }

    func close() { outer("kill-server") }
}
