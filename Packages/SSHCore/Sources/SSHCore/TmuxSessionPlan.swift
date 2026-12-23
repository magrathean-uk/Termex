import Foundation

public struct TmuxSessionConfig: Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var username: String
    public var hostname: String
    public var workingDirectory: String?
    public var startupCommand: String?
    public var environment: [String: String]
    /// The app draws the terminal as UTF-8, whatever locale the server reports.
    public var terminalIsUTF8: Bool

    public init(
        id: UUID,
        name: String,
        username: String,
        hostname: String,
        workingDirectory: String? = nil,
        startupCommand: String? = nil,
        environment: [String: String] = [:],
        terminalIsUTF8: Bool = true
    ) {
        self.id = id
        self.name = name
        self.username = username
        self.hostname = hostname
        self.workingDirectory = workingDirectory
        self.startupCommand = startupCommand
        self.environment = environment
        self.terminalIsUTF8 = terminalIsUTF8
    }
}

public enum TmuxAttachResult: String, Sendable, Equatable {
    /// Reattached to an existing session that still has live work.
    case attached
    /// A new session was created (first connection, or the user chose to start afresh).
    case created
    /// Restoring, but the session is missing or every pane has exited. Nothing was created.
    case sessionGone
    case tmuxMissing
    /// tmux is there, but older than `TmuxSessionPlan.minimumTmuxVersion`.
    case tmuxTooOld
    case attachFailed
    case workingDirectoryMissing
    case startupCommandFailed

    public static let attachedMarker = "__TERMEX_TMUX_ATTACHED__"
    public static let createdMarker = "__TERMEX_TMUX_CREATED__"
    public static let sessionGoneMarker = "__TERMEX_TMUX_SESSION_GONE__"
    public static let tmuxMissingMarker = "__TERMEX_TMUX_TMUX_MISSING__"
    public static let tmuxTooOldMarker = "__TERMEX_TMUX_TOO_OLD__"
    public static let attachFailedMarker = "__TERMEX_TMUX_ATTACH_FAILED__"
    public static let workingDirectoryMissingMarker = "__TERMEX_TMUX_WORKING_DIRECTORY_MISSING__"
    public static let startupCommandFailedMarker = "__TERMEX_TMUX_STARTUP_COMMAND_FAILED__"

    public var marker: String {
        switch self {
        case .attached:
            return Self.attachedMarker
        case .created:
            return Self.createdMarker
        case .sessionGone:
            return Self.sessionGoneMarker
        case .tmuxMissing:
            return Self.tmuxMissingMarker
        case .tmuxTooOld:
            return Self.tmuxTooOldMarker
        case .attachFailed:
            return Self.attachFailedMarker
        case .workingDirectoryMissing:
            return Self.workingDirectoryMissingMarker
        case .startupCommandFailed:
            return Self.startupCommandFailedMarker
        }
    }

    public init?(marker: String) {
        switch marker {
        case Self.attachedMarker:
            self = .attached
        case Self.createdMarker:
            self = .created
        case Self.sessionGoneMarker:
            self = .sessionGone
        case Self.tmuxMissingMarker:
            self = .tmuxMissing
        case Self.tmuxTooOldMarker:
            self = .tmuxTooOld
        case Self.attachFailedMarker:
            self = .attachFailed
        case Self.workingDirectoryMissingMarker:
            self = .workingDirectoryMissing
        case Self.startupCommandFailedMarker:
            self = .startupCommandFailed
        default:
            return nil
        }
    }

    public static func fromMarker(_ marker: String) -> TmuxAttachResult? {
        TmuxAttachResult(marker: marker)
    }
}

/// Why the tmux client of an attached session stopped, as the attach script reports it.
public enum TmuxClientEnd: String, Sendable, Equatable, CaseIterable {
    /// The user detached. The session goes on.
    case detached = "__TERMEX_TMUX_DETACHED__"
    /// The session is gone from the server.
    case sessionEnded = "__TERMEX_TMUX_SESSION_ENDED__"

    public var marker: String { rawValue }
}

/// Why the app is attaching. Decides what happens when the saved session is not there.
public enum TmuxAttachIntent: Sendable, Equatable {
    /// First connection: attach, or create when missing (or when every pane is dead).
    case initial
    /// Restoring a session the app already confirmed: never create one silently.
    case restore
    /// The user explicitly asked for a fresh session after a restore found none.
    case startNew
}

public enum TmuxSessionPlan {
    public static let remotePathBootstrap = #"export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH""#
    public static let attachSuccessMarker = TmuxAttachResult.attachedMarker
    public static let attachFailureMarker = TmuxAttachResult.attachFailedMarker
    /// The first version with `set-hook`, which confirms the attach.
    public static let minimumTmuxVersion = "2.2"
    /// Printed by the loader once it reads the terminal, and the terminal no longer echoes.
    public static let scriptReadyMarker = "__TERMEX_TMUX_SCRIPT_READY__"
    private static let serverIDOption = "@termexServerID"
    private static let markerBootstrap = """
    termex_tmux_marker_prefix='__TERMEX_TMUX_'
    termex_tmux_marker_attached="${termex_tmux_marker_prefix}ATTACHED__"
    termex_tmux_marker_created="${termex_tmux_marker_prefix}CREATED__"
    termex_tmux_marker_session_gone="${termex_tmux_marker_prefix}SESSION_GONE__"
    termex_tmux_marker_missing="${termex_tmux_marker_prefix}TMUX_MISSING__"
    termex_tmux_marker_too_old="${termex_tmux_marker_prefix}TOO_OLD__"
    termex_tmux_marker_attach_failed="${termex_tmux_marker_prefix}ATTACH_FAILED__"
    termex_tmux_marker_working_directory_missing="${termex_tmux_marker_prefix}WORKING_DIRECTORY_MISSING__"
    termex_tmux_marker_startup_failed="${termex_tmux_marker_prefix}STARTUP_COMMAND_FAILED__"
    termex_tmux_marker_detached="${termex_tmux_marker_prefix}DETACHED__"
    termex_tmux_marker_session_ended="${termex_tmux_marker_prefix}SESSION_ENDED__"

    # The start files of a login shell can extend PATH or move the tmux sockets. This
    # script runs without them, so it asks once, and only when something is not found.
    termex_login_environment=""
    termex_read_login_value() {
        if [ -z "$termex_login_environment" ]; then
            termex_login_environment=$("${SHELL:-/bin/sh}" -l -c env </dev/null 2>/dev/null) || true
        fi
        termex_login_value=$(printf '%s\\n' "$termex_login_environment" | sed -n "s/^$1=//p" | sed -n 1p)
    }
    """

    // MARK: - Getting the script to the server

    /// Runs on the server's terminal in place of the login shell, reads the script from
    /// there and runs it. One line that every login shell accepts: no `!` (csh history),
    /// no line break and no single quote inside the quotes, no doubled backslash (fish).
    /// The script is not part of it, because a command line is visible to other accounts
    /// of the server for as long as it runs. The marker is printed in two parts, so an
    /// echo of this line never looks like the answer.
    public static let loaderCommand = "/bin/sh -c '"
        + #"stty -echo 2>/dev/null; printf "\n%s%s\n" __TERMEX_TMUX_ SCRIPT_READY__; termex_script=; "#
        + #"while IFS= read -r termex_line; do case $termex_line in .) stty echo 2>/dev/null; "#
        + #"eval "$(printf %b "$termex_script")"; exit;; esac; termex_script=$termex_script$termex_line; done; exit 1"#
        + "'"

    /// The same line for a prompt, for servers that run no commands. It holds no secret, and
    /// the leading space keeps it out of the history of many shells. There is no `exec`: if
    /// the prompt belongs to a session that the user's start files opened, it must survive.
    public static let loaderInput = " " + loaderCommand + "\n"

    /// What the loader reads: the script in short lines, because a terminal accepts only
    /// limited ones, and a line with a dot. Everything but plain characters is written in octal.
    public static func scriptInput(for script: String) -> String {
        let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 _-/=:;,@#{}()[]<>|&*+?".utf8)
        var lines: [String] = []
        var line = ""
        for byte in script.utf8 {
            if plain.contains(byte) {
                line.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                let octal = String(byte, radix: 8)
                line += #"\0"# + String(repeating: "0", count: 3 - octal.count) + octal
            }
            if line.utf8.count >= 200 {
                lines.append(line)
                line = ""
            }
        }
        if !line.isEmpty { lines.append(line) }
        lines.append(".")
        return lines.joined(separator: "\n") + "\n"
    }

    public static func sessionName(for config: TmuxSessionConfig) -> String {
        let endpointBase = "\(config.username)-\(config.hostname)-tmux"
        let base = sanitizedSlug(from: endpointBase)
        let trimmedBase = String(base.prefix(36))
        return "\(trimmedBase)\(sessionNameSuffix(for: config))"
    }

    /// The part of the session name that stays the same when the host or user name is edited.
    private static func sessionNameSuffix(for config: TmuxSessionConfig) -> String {
        "-" + String(config.id.uuidString.lowercased().prefix(8))
    }

    public static func prepareScript(for config: TmuxSessionConfig) -> String {
        return """
        \(remotePathBootstrap)
        \(markerBootstrap)
        \(workingDirectorySetup(for: config.workingDirectory))
        \(tmuxAvailabilityCheck)

        \(sessionDecision(for: config, intent: .initial))

        echo READY:\(sessionName(for: config))
        """
    }

    /// The whole script for `scriptInput(for:)`. It always runs in `/bin/sh`.
    public static func attachCommand(
        for config: TmuxSessionConfig,
        intent: TmuxAttachIntent = .initial
    ) -> String {
        let clientOptions = config.terminalIsUTF8 ? "-u " : ""
        return """
        \(remotePathBootstrap)
        \(markerBootstrap)
        if [ -n "$TMUX" ]; then
            echo "ERROR: This account starts tmux by itself. Connect without tmux in Termex, or do not start tmux in the shell's start files."
            printf '\\n%s\\n' "$termex_tmux_marker_attach_failed"
            exit 1
        fi
        \(workingDirectorySetup(for: config.workingDirectory, failureResult: .workingDirectoryMissing))
        \(tmuxAvailabilityCheck)
        \(sessionDecision(for: config, intent: intent))
        \(startupCommandBlock(for: config))
        attach_hook="run-shell \\"printf %s $termex_attach_marker > #{client_tty}; tmux set-hook -u -t '#{session_id}' client-attached >/dev/null 2>&1 || true\\""
        tmux set-hook -t "$termex_session" client-attached "$attach_hook" >/dev/null 2>&1 || printf '\\n%s\\n' "$termex_attach_marker"
        tmux \(clientOptions)attach-session -t "$termex_session"
        tmux_status=$?
        if [ "$tmux_status" -ne 0 ]; then
            printf '\\n%s\\n' "$termex_tmux_marker_attach_failed"
        elif tmux has-session -t "$termex_session" 2>/dev/null; then
            printf '\\n%s\\n' "$termex_tmux_marker_detached"
        else
            printf '\\n%s\\n' "$termex_tmux_marker_session_ended"
        fi
        exit "$tmux_status"
        """
    }

    /// Stops with its own marker when tmux is missing or too old. An old tmux cannot
    /// confirm the attach, so the app would only wait for its time limit.
    private static let tmuxAvailabilityCheck = """
    termex_has_tmux() {
        command -v tmux >/dev/null 2>&1 && tmux -V 2>/dev/null | grep -Eq '^tmux[[:space:]]+'
    }
    if ! termex_has_tmux; then
        termex_read_login_value PATH
        PATH="$PATH:$termex_login_value"
    fi
    if ! termex_has_tmux; then
        echo "ERROR: tmux is required on the remote host. Install tmux and reconnect."
        printf '\\n%s\\n' "$termex_tmux_marker_missing"
        exit 1
    fi
    case "$(tmux -V)" in
        "tmux 0."*|"tmux 1."*|"tmux 2.0"*|"tmux 2.1"|"tmux 2.1"[a-z]*)
            echo "ERROR: $(tmux -V) is too old. Persistent sessions need tmux \(minimumTmuxVersion) or later on the remote host."
            printf '\\n%s\\n' "$termex_tmux_marker_too_old"
            exit 1
            ;;
    esac
    """

    /// Defines `termex_find_session`, which sets `termex_session` to the tmux id of this
    /// server's session, or to nothing when there is none.
    ///
    /// A session carries the server's identifier in a user option, so it is found after the
    /// user renamed it in tmux. Sessions of earlier versions have only the generated name,
    /// of which the id suffix also survives an edited host or user name. A session with a
    /// live pane goes before one without, then the most recently active. An error other
    /// than "tmux is not running" stops the script: it says nothing about the session.
    private static func sessionLookup(for config: TmuxSessionConfig) -> String {
        let suffixPattern = shellQuoted(sessionNameSuffix(for: config) + "$")
        return """
        termex_server_id=\(shellQuoted(config.id.uuidString.lowercased()))
        termex_attach_failed() {
            printf '%s\\n' "$1"
            printf '\\n%s\\n' "$termex_tmux_marker_attach_failed"
            exit 1
        }
        termex_find_session() {
            termex_session=""
            termex_panes=$(tmux list-panes -a -F '#{pane_dead} #{session_activity} #{session_id} #{session_name}' 2>&1) || {
                case "$termex_panes" in
                    *"no server running"*|*"No such file or directory"*|*"Connection refused"*) return 0 ;;
                esac
                termex_attach_failed "$termex_panes"
            }
            for termex_dead in 0 1; do
                termex_rows=$(printf '%s\\n' "$termex_panes" | grep "^$termex_dead " | sort -k2,2nr) || true
                termex_seen=" "
                for termex_id in $(printf '%s\\n' "$termex_rows" | cut -d ' ' -f 3); do
                    case "$termex_seen" in
                        *" $termex_id "*) continue ;;
                    esac
                    termex_seen="$termex_seen$termex_id "
                    termex_owner=$(tmux show-options -t "$termex_id" -v \(serverIDOption) 2>/dev/null) || termex_owner=""
                    if [ "$termex_owner" = "$termex_server_id" ]; then
                        termex_session=$termex_id
                        return 0
                    fi
                done
                termex_session=$(printf '%s\\n' "$termex_rows" | grep -e \(suffixPattern) | sed -n 1p | cut -d ' ' -f 3) || termex_session=""
                if [ -n "$termex_session" ]; then
                    return 0
                fi
            done
        }
        """
    }

    /// Decides, without attaching, what happens to the session. Sets `termex_session` and
    /// `termex_attach_marker`, which is the attached marker (live session reused) or the
    /// created marker (new session). On a restore that finds nothing alive it prints
    /// the session-gone marker and exits without creating anything. A session with a
    /// live pane in any window is never killed; an unreadable pane list counts as
    /// "live" so an unclear answer leaves the session alone. The start directory
    /// matters only when a session is created, so it is checked just before that.
    static func sessionDecision(for config: TmuxSessionConfig, intent: TmuxAttachIntent) -> String {
        let session = shellQuoted(sessionName(for: config))
        let gone = """
        printf '\\n%s\\n' "$termex_tmux_marker_session_gone"
        exit 1
        """
        let clearDead = """
        termex_require_session_dir
        tmux kill-session -t "$termex_session" >/dev/null 2>&1 || true
        termex_session=""
        """
        let allDeadAction = intent == .restore ? gone : clearDead
        let missingAction = intent == .restore ? gone : ":"
        return """
        \(sessionLookup(for: config))
        termex_find_session
        if [ -z "$termex_session" ]; then
            termex_read_login_value TMUX_TMPDIR
            if [ -d "$termex_login_value" ] && [ "$termex_login_value" != "$TMUX_TMPDIR" ]; then
                export TMUX_TMPDIR="$termex_login_value"
                termex_find_session
            fi
        fi
        termex_attach_marker="$termex_tmux_marker_attached"
        if [ -n "$termex_session" ]; then
            termex_dead_flags=$(tmux list-panes -s -t "$termex_session" -F '#{pane_dead}' 2>/dev/null) || termex_dead_flags=""
            if [ -n "$termex_dead_flags" ] && ! printf '%s\\n' "$termex_dead_flags" | grep -qx '0'; then
                \(allDeadAction)
            fi
        else
            \(missingAction)
        fi
        if [ -n "$termex_session" ]; then
            # A generated name follows an edited host or user name. A name the user chose stays.
            if printf '%s\\n' "$termex_panes" | cut -d ' ' -f 3- | grep -e "^[$]${termex_session#?} .*"\(shellQuoted(sessionNameSuffix(for: config) + "$")) >/dev/null; then
                tmux rename-session -t "$termex_session" \(session) >/dev/null 2>&1 || true
            fi
        else
            termex_require_session_dir
            if termex_created=$(tmux new-session -d -s \(session) -c "$session_dir" -P -F '#{session_id} #{window_index}'\(config.environment.isEmpty ? "" : " 'sleep 60'")); then
                termex_session=${termex_created%% *}
                \(environmentSetup(for: config.environment))
                tmux set-option -t "$termex_session" remain-on-exit on >/dev/null 2>&1 || true
                termex_attach_marker="$termex_tmux_marker_created"
            else
                # Another device may have created it in the meantime.
                termex_find_session
                if [ -z "$termex_session" ]; then
                    termex_attach_failed "ERROR: tmux could not create a session."
                fi
            fi
        fi
        tmux set-option -t "$termex_session" \(serverIDOption) "$termex_server_id" >/dev/null 2>&1 || true
        """
    }

    /// Gives the values to the new session only. An export would reach every later session
    /// when this one starts the tmux server, and none when the server runs already. The
    /// first window is a placeholder until the values are set, so every shell sees them.
    /// They are not arguments of `new-session`, because a tmux server that it starts keeps
    /// showing them in the process list.
    private static func environmentSetup(for environment: [String: String]) -> String {
        guard !environment.isEmpty else { return ":" }
        let values = environment
            .filter { isValidEnvironmentName($0.key) }
            .sorted { $0.key < $1.key }
            .map { name, value in
                // tmux takes a semicolon at the end of an argument as the end of the command.
                let argument = value.hasSuffix(";") ? value.dropLast() + #"\;"# : value
                return "tmux set-environment -t \"$termex_session\" \(name) \(shellQuoted(argument)) || true"
            }
        return (values + [
            """
            if ! tmux new-window -k -t "$termex_session:${termex_created##* }" -c "$session_dir"; then
                tmux kill-session -t "$termex_session" >/dev/null 2>&1 || true
                termex_attach_failed "ERROR: tmux could not open a window."
            fi
            """
        ]).joined(separator: "\n")
    }

    /// The working-directory setup plus the session decision, ending by printing the
    /// chosen marker. Lets tests exercise the decision without `attach-session`.
    static func decisionProbeScript(for config: TmuxSessionConfig, intent: TmuxAttachIntent) -> String {
        """
        \(remotePathBootstrap)
        \(markerBootstrap)
        \(workingDirectorySetup(for: config.workingDirectory))
        \(sessionDecision(for: config, intent: intent))
        printf '%s\\n' "$termex_attach_marker"
        """
    }

    /// Session decision, then the startup block, without attaching. Lets tests
    /// check where startup keys go.
    static func startupProbeScript(for config: TmuxSessionConfig, intent: TmuxAttachIntent) -> String {
        """
        \(remotePathBootstrap)
        \(markerBootstrap)
        \(workingDirectorySetup(for: config.workingDirectory))
        \(sessionDecision(for: config, intent: intent))
        \(startupCommandBlock(for: config))
        printf '%s\\n' "$termex_attach_marker"
        """
    }

    public static func requirementsSummary(for config: TmuxSessionConfig) -> String {
        let workingDirectory = normalizedText(config.workingDirectory)
        let directorySummary = workingDirectory.isEmpty ? "~" : workingDirectory
        let startupSummary = normalizedText(config.startupCommand).isEmpty
            ? ""
            : " Startup command will run on first attach."
        return "Remote prerequisites: tmux \(minimumTmuxVersion) or later. New sessions start in \(directorySummary).\(startupSummary)"
    }

    /// Works out `session_dir` and defines `termex_require_session_dir`, which
    /// reports a missing directory and exits.
    static func workingDirectorySetup(
        for requestedWorkingDirectory: String?,
        failureResult: TmuxAttachResult? = nil
    ) -> String {
        let quotedDirectory = shellQuoted(normalizedText(requestedWorkingDirectory))
        let missingDirectoryHandling: String
        if let failureResult {
            missingDirectoryHandling = """
            echo \"ERROR: Working directory does not exist: $session_dir\"
            printf '\\n%s\\n' "$\(markerVariableName(for: failureResult))"
            exit 1
            """
        } else {
            missingDirectoryHandling = """
            echo \"ERROR: Working directory does not exist: $session_dir\"
            exit 1
            """
        }
        return """
        requested_dir=\(quotedDirectory)
        session_dir=\"$HOME\"
        if [ -n \"$requested_dir\" ]; then
            case \"$requested_dir\" in
                \"~\")
                    session_dir=\"$HOME\"
                    ;;
                \"~/\"*)
                    session_dir=\"$HOME/${requested_dir#\"~/\"}\"
                    ;;
                *)
                    session_dir=\"$requested_dir\"
                    ;;
            esac
        fi

        termex_require_session_dir() {
            if [ ! -d \"$session_dir\" ]; then
                \(missingDirectoryHandling)
            fi
        }
        """
    }

    /// Startup keys are typed into the session's pane, so they are only safe in
    /// a session this very script created: its pane is a fresh shell at a
    /// prompt. In an existing session the pane may be running a foreground
    /// program that would receive them as input, so nothing is sent there,
    /// whatever the stored marker says.
    ///
    /// The command and the check of its result are one typed line, because a
    /// second line would go into a program that the command starts. The marker is
    /// typed in two parts, so the echo of the line never looks like a failure.
    static func startupCommandBlock(for config: TmuxSessionConfig) -> String {
        let command = normalizedText(config.startupCommand)
        let startup = shellQuoted(command)
        let typedLine = shellQuoted(
            "eval \(shellQuoted(command)) || printf '\\n%s%s\\n' __TERMEX_TMUX_ STARTUP_COMMAND_FAILED__"
        )
        return """
        startup_command=\(startup)
        startup_marker='@termexStartupCommand'

        if [ -n \"$startup_command\" ] && [ \"$termex_attach_marker\" = \"$termex_tmux_marker_created\" ]; then
            startup_already_ran=$(tmux show-options -t \"$termex_session\" -v \"$startup_marker\" 2>/dev/null || true)
            if [ \"$startup_already_ran\" != \"$startup_command\" ]; then
                tmux send-keys -t \"$termex_session:\" \(typedLine) C-m
                tmux set-option -t \"$termex_session\" \"$startup_marker\" \"$startup_command\" >/dev/null 2>&1 || true
            fi
        fi
        """
    }

    private static func isValidEnvironmentName(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first,
              (CharacterSet.letters.contains(first) || first == "_")
        else {
            return false
        }
        return value.unicodeScalars.dropFirst().allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
    }

    private static func markerVariableName(for result: TmuxAttachResult) -> String {
        switch result {
        case .attached:
            return "termex_tmux_marker_attached"
        case .created:
            return "termex_tmux_marker_created"
        case .sessionGone:
            return "termex_tmux_marker_session_gone"
        case .tmuxMissing:
            return "termex_tmux_marker_missing"
        case .tmuxTooOld:
            return "termex_tmux_marker_too_old"
        case .attachFailed:
            return "termex_tmux_marker_attach_failed"
        case .workingDirectoryMissing:
            return "termex_tmux_marker_working_directory_missing"
        case .startupCommandFailed:
            return "termex_tmux_marker_startup_failed"
        }
    }

    private static func sanitizedSlug(from raw: String) -> String {
        let lowercased = raw.lowercased()
        let filtered = lowercased.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }
            .joined()
        let collapsed = filtered.replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
        let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "termex" : trimmed
    }

    // Internal-not-private so `TmuxSessionPlanShellQuotingTests` can fuzz
    // this against real shells (sh / bash / zsh / dash). The function is the
    // entire injection-defense surface for `tmuxAttachCommand` etc., which
    // splice user-controlled hostname / username text into shell scripts.
    static func shellQuoted(_ value: String) -> String {
        // By unicode scalar: a quote and a combining mark after it are one Character, and a
        // search for the quote alone does not find it there. The shell does.
        var quoted = "'"
        for scalar in value.unicodeScalars {
            if scalar == "'" {
                quoted += "'\"'\"'"
            } else {
                quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "'"
    }

    private static func normalizedText(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
