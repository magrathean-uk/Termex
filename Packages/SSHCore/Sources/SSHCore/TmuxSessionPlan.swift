import Foundation

public struct TmuxSessionConfig: Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var username: String
    public var hostname: String
    public var workingDirectory: String?
    public var startupCommand: String?
    public var environment: [String: String]

    public init(
        id: UUID,
        name: String,
        username: String,
        hostname: String,
        workingDirectory: String? = nil,
        startupCommand: String? = nil,
        environment: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.username = username
        self.hostname = hostname
        self.workingDirectory = workingDirectory
        self.startupCommand = startupCommand
        self.environment = environment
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
    case attachFailed
    case workingDirectoryMissing
    case startupCommandFailed

    public static let attachedMarker = "__TERMEX_TMUX_ATTACHED__"
    public static let createdMarker = "__TERMEX_TMUX_CREATED__"
    public static let sessionGoneMarker = "__TERMEX_TMUX_SESSION_GONE__"
    public static let tmuxMissingMarker = "__TERMEX_TMUX_TMUX_MISSING__"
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
    private static let tmuxAvailabilityCheck = #"if ! command -v tmux >/dev/null 2>&1 || ! tmux -V 2>/dev/null | grep -Eq '^tmux[[:space:]]+'; then"#
    private static let markerBootstrap = """
    termex_tmux_marker_prefix='__TERMEX_TMUX_'
    termex_tmux_marker_attached="${termex_tmux_marker_prefix}ATTACHED__"
    termex_tmux_marker_created="${termex_tmux_marker_prefix}CREATED__"
    termex_tmux_marker_session_gone="${termex_tmux_marker_prefix}SESSION_GONE__"
    termex_tmux_marker_missing="${termex_tmux_marker_prefix}TMUX_MISSING__"
    termex_tmux_marker_attach_failed="${termex_tmux_marker_prefix}ATTACH_FAILED__"
    termex_tmux_marker_working_directory_missing="${termex_tmux_marker_prefix}WORKING_DIRECTORY_MISSING__"
    termex_tmux_marker_startup_failed="${termex_tmux_marker_prefix}STARTUP_COMMAND_FAILED__"
    """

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
        \(environmentExports(for: config.environment))
        \(workingDirectorySetup(for: config.workingDirectory))
        \(tmuxAvailabilityCheck)
            echo "ERROR: tmux is required on the remote host. Install tmux and reconnect."
            exit 1
        fi

        \(sessionDecision(for: config, intent: .initial))

        echo READY:\(sessionName(for: config))
        """
    }

    public static func attachCommand(
        for config: TmuxSessionConfig,
        intent: TmuxAttachIntent = .initial
    ) -> String {
        let rawSessionName = sessionName(for: config)
        let session = shellQuoted(rawSessionName)
        let startupBlock = startupCommandBlock(for: config)

        // The script is typed at a prompt, so this shell must not save it, or the exported values, as history.
        return """
        unset HISTFILE
        \(remotePathBootstrap)
        \(markerBootstrap)
        \(environmentExports(for: config.environment))
        \(workingDirectorySetup(for: config.workingDirectory, failureResult: .workingDirectoryMissing))
        \(tmuxAvailabilityCheck)
            echo "ERROR: tmux is required on the remote host. Install tmux and reconnect."
            printf '\\n%s\\n' "$termex_tmux_marker_missing"
            exit 1
        fi
        \(sessionDecision(for: config, intent: intent))
        \(startupBlock)
        attach_hook="run-shell \\"printf %s $termex_attach_marker > #{client_tty}; tmux set-hook -u -t \(rawSessionName) client-attached >/dev/null 2>&1 || true\\""
        tmux set-hook -t \(session) client-attached "$attach_hook" >/dev/null 2>&1 || true
        tmux attach-session -t \(session)
        tmux_status=$?
        if [ "$tmux_status" -ne 0 ]; then
            printf '\\n%s\\n' "$termex_tmux_marker_attach_failed"
        fi
        exit "$tmux_status"
        """
    }

    /// Editing the host or user name changes the session name, but not its id suffix.
    /// When no session has the current name, renames this server's earlier session to
    /// it, so the rest of the script finds the running work. If several match, one with
    /// a live pane wins, then the most recently active. The session is addressed by its
    /// tmux id because tmux may print a non-ASCII name differently.
    private static func earlierSessionRename(for config: TmuxSessionConfig) -> String {
        let session = shellQuoted(sessionName(for: config))
        let suffixPattern = shellQuoted(sessionNameSuffix(for: config) + "$")
        return """
        if ! tmux has-session -t \(session) 2>/dev/null; then
            termex_earlier_session=$(tmux list-panes -a -F '#{pane_dead} #{session_activity} #{session_id} #{session_name}' 2>/dev/null | grep -e \(suffixPattern) | sort -k1,1 -k2,2nr | sed -n 1p | cut -d ' ' -f 3) || termex_earlier_session=""
            if [ -n "$termex_earlier_session" ]; then
                tmux rename-session -t "$termex_earlier_session" \(session) >/dev/null 2>&1 || true
            fi
        fi
        """
    }

    /// Decides, without attaching, what happens to the session. Sets
    /// `termex_attach_marker` to the attached marker (live session reused) or the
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
        tmux kill-session -t \(session) >/dev/null 2>&1 || true
        """
        let allDeadAction = intent == .restore ? gone : clearDead
        let missingAction = intent == .restore ? gone : ":"
        return """
        \(earlierSessionRename(for: config))
        termex_attach_marker="$termex_tmux_marker_attached"
        if tmux has-session -t \(session) 2>/dev/null; then
            termex_panes=$(tmux list-panes -s -t \(session) -F '#{pane_dead}' 2>/dev/null) || termex_panes=""
            if [ -n "$termex_panes" ] && ! printf '%s\\n' "$termex_panes" | grep -qx '0'; then
                \(allDeadAction)
            fi
        else
            \(missingAction)
        fi
        if ! tmux has-session -t \(session) 2>/dev/null; then
            termex_require_session_dir
            if tmux new-session -d -s \(session) -c "$session_dir" "${SHELL}"; then
                tmux set-option -t \(session) remain-on-exit on >/dev/null 2>&1 || true
                termex_attach_marker="$termex_tmux_marker_created"
            elif ! tmux has-session -t \(session) 2>/dev/null; then
                printf '\\n%s\\n' "$termex_tmux_marker_attach_failed"
                exit 1
            fi
        fi
        """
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
        return "Remote prerequisites: tmux. New sessions start in \(directorySummary).\(startupSummary)"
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
        let session = shellQuoted(sessionName(for: config))
        let command = normalizedText(config.startupCommand)
        let startup = shellQuoted(command)
        let typedLine = shellQuoted(
            "eval \(shellQuoted(command)) || printf '\\n%s%s\\n' __TERMEX_TMUX_ STARTUP_COMMAND_FAILED__"
        )
        return """
        startup_command=\(startup)
        startup_marker='@termexStartupCommand'

        if [ -n \"$startup_command\" ] && [ \"$termex_attach_marker\" = \"$termex_tmux_marker_created\" ]; then
            startup_already_ran=$(tmux show-options -t \(session) -v \"$startup_marker\" 2>/dev/null || true)
            if [ \"$startup_already_ran\" != \"$startup_command\" ]; then
                tmux send-keys -t \(session) \(typedLine) C-m
                tmux set-option -t \(session) \"$startup_marker\" \"$startup_command\" >/dev/null 2>&1 || true
            fi
        fi
        """
    }

    private static func environmentExports(for environment: [String: String]) -> String {
        environment
            .filter { isValidEnvironmentName($0.key) }
            .sorted { $0.key < $1.key }
            .map { "export \($0.key)=\(shellQuoted($0.value))" }
            .joined(separator: "\n")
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
        guard !value.isEmpty else { return "''" }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private static func normalizedText(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
