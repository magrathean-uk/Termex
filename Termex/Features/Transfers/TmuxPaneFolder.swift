import Foundation
import SSHCore

/// Asks tmux on the server for the folder of the pane that the user works in. tmux keeps the shell's own folder
/// reports to itself, so the terminal never hears of them.
enum TmuxPaneFolder {
    private static let startMarker = "__TERMEX_FOLDER__"
    private static let endMarker = "__TERMEX_FOLDER_END__"

    /// Nil when tmux gives no usable answer in time; the user is asked for the folder then.
    static func current(
        serverID: UUID,
        executor: any RemoteCommandExecuting,
        timeout: TimeInterval = 6
    ) async -> String? {
        guard let result = try? await executor.execute(command(serverID: serverID), timeout: timeout) else { return nil }
        return folder(in: result.stdout)
    }

    /// One line that every login shell accepts: no `!`, no line break and no single quote inside the quotes. The
    /// session is found by the option that the attach script sets, because the user can rename it. If it is not
    /// found, tmux or its socket can be in a place that only the login shell's start files name.
    static func command(serverID: UUID) -> String {
        // With -u, because tmux otherwise replaces letters outside ASCII when the server's locale is not UTF-8.
        let script = ##"""
        \##(TmuxSessionPlan.remotePathBootstrap);
        termex_ask() {
        for termex_id in $(tmux list-sessions -F "#{session_id}" 2>/dev/null); do
        if [ "$(tmux show-options -t "$termex_id" -v @termexServerID 2>/dev/null)" = "\##(serverID.uuidString.lowercased())" ]; then
        termex_dir=$(tmux -u display-message -p -t "$termex_id" "#{pane_current_path}" 2>/dev/null);
        printf "%s%s%s" "\##(startMarker)" "$termex_dir" "\##(endMarker)";
        return 0;
        fi;
        done;
        return 1;
        };
        termex_ask || {
        termex_env=$("${SHELL:-/bin/sh}" -l -c env </dev/null 2>/dev/null);
        PATH="$PATH:$(printf "%s" "$termex_env" | sed -n "s/^PATH=//p" | sed -n 1p)";
        termex_dir=$(printf "%s" "$termex_env" | sed -n "s/^TMUX_TMPDIR=//p" | sed -n 1p);
        if [ -d "$termex_dir" ]; then export TMUX_TMPDIR="$termex_dir"; fi;
        termex_ask;
        }
        """##
        return "/bin/sh -c '" + script.replacingOccurrences(of: "\n", with: " ") + "'"
    }

    /// The folder in the command's output. Start files can print around it.
    static func folder(in output: Data) -> String? {
        guard let text = String(data: output, encoding: .utf8),
              let start = text.range(of: startMarker, options: .literal),
              let end = text.range(of: endMarker, options: .literal, range: start.upperBound..<text.endIndex)
        else { return nil }
        let folder = String(text[start.upperBound..<end.lowerBound])
        let hasControlCharacter = folder.unicodeScalars.contains { $0.properties.generalCategory == .control }
        return folder.hasPrefix("/") && !hasControlCharacter ? folder : nil
    }
}
