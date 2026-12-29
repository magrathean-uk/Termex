import Foundation
import SSHCore

/// Extra commands for the demo server shell. Anything not handled here falls
/// through to `LocalTerminalSession`, which owns the file built-ins.
final class DemoShellCommands {
    private let fileManager = FileManager.default
    private let bootDate = Date().addingTimeInterval(-(14 * 86_400 + 22 * 3_600 + 45 * 60))

    func run(_ line: String, in shell: LocalTerminalSession) -> LocalTerminalCommandResult {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return .output("") }

        // `a && b` and `a; b` run in order. Every simulated command succeeds,
        // so both forms behave the same.
        let chain = trimmed
            .components(separatedBy: "&&")
            .flatMap { $0.components(separatedBy: ";") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if chain.count > 1 {
            var output = ""
            for command in chain {
                switch run(command, in: shell) {
                case .output(let text):
                    output += text
                case .exit(let text):
                    return .exit(output + text)
                }
            }
            return .output(output)
        }

        if let redirect = redirection(in: trimmed) {
            return .output(write(redirect, in: shell))
        }

        let tokens = shell.splitCommand(trimmed)
        guard let command = tokens.first else { return .output("") }
        let args = Array(tokens.dropFirst())

        do {
            switch command {
            case "exit", "logout":
                return .exit("logout\nConnection to \(DemoServer.hostname) closed.\n")
            case "help":
                return .output(help)
            case "ls", "ll", "la":
                let flags = command == "ll" ? ["-l"] : command == "la" ? ["-la"] : []
                return .output(try ls(flags + args, in: shell))
            case "head", "tail":
                return .output(try headTail(command, args, in: shell))
            case "wc":
                return .output(try wc(args, in: shell))
            case "grep":
                return .output(try grep(args, in: shell))
            case "cp":
                return .output(try copyOrMove(args, move: false, in: shell))
            case "mv":
                return .output(try copyOrMove(args, move: true, in: shell))
            case "rm" where args.contains(where: { $0.hasPrefix("-") }):
                return .output(try removeRecursive(args, in: shell))
            case "rmdir":
                return .output(try rmdir(args, in: shell))
            case "chmod":
                return .output(try chmod(args, in: shell))
            case "whoami":
                return .output("\(DemoServer.username)\n")
            case "id":
                return .output("uid=1000(demo) gid=1000(demo) groups=1000(demo),27(sudo),998(docker)\n")
            case "hostname":
                return .output("\(DemoServer.machineName)\n")
            case "uname":
                return .output(args.contains("-a")
                    ? "Linux \(DemoServer.machineName) 6.8.0-45-generic #45-Ubuntu SMP aarch64 GNU/Linux\n"
                    : "Linux\n")
            case "uptime":
                return .output(uptime + "\n")
            case "w":
                return .output(uptime + "\nUSER     TTY      FROM             LOGIN@   IDLE   WHAT\ndemo     pts/0    10.0.0.2         \(timeString(Date()))    0.00s  w\n")
            case "df":
                return .output(df)
            case "free":
                return .output(free)
            case "ps":
                return .output(ps)
            case "top", "htop":
                return .output(top)
            case "systemctl", "service":
                return .output(systemctl(args))
            case "tmux":
                return .output(tmux(args))
            case "git":
                return .output(git(args, in: shell))
            case "curl", "wget":
                return .output(curl(args))
            case "ping":
                return .output(ping(args))
            case "ssh", "scp", "sftp":
                return .output("\(command): this demo shell has no outbound network. Open another saved server from the Termex server list instead.\n")
            case "sudo", "su":
                return .output("[sudo] demo mode: administrator commands are not simulated.\n")
            case "vi", "vim", "nano", "emacs":
                return .output("\(command): full-screen editors are not simulated. Tap Files in the toolbar and open the file to edit it in Termex.\n")
            case "history":
                return .output("    1  cd projects/website\n    2  git status\n    3  ./scripts/deploy.sh staging\n    4  tail -n 20 logs/app.log\n")
            case "bash", "sh", "./scripts/deploy.sh", "scripts/deploy.sh", "./deploy.sh",
                 "./scripts/backup.sh", "scripts/backup.sh", "./backup.sh":
                return .output(try script(command, args, in: shell))
            case "which":
                return .output(args.map { "/usr/bin/\($0)" }.joined(separator: "\n") + (args.isEmpty ? "" : "\n"))
            case "neofetch", "fastfetch":
                return .output(neofetch)
            default:
                return .output(shell.execute(trimmed))
            }
        } catch {
            return .output("\(command): \(error.localizedDescription)\n")
        }
    }

    // MARK: - Files

    private func ls(_ args: [String], in shell: LocalTerminalSession) throws -> String {
        let flags = args.filter { $0.hasPrefix("-") }.joined()
        let showAll = flags.contains("a")
        let long = flags.contains("l")
        let human = flags.contains("h")
        let targets = args.filter { !$0.hasPrefix("-") }
        let paths = targets.isEmpty ? ["."] : targets

        lazy var formatter = Self.listingDateFormatter()
        var output = ""
        for (index, path) in paths.enumerated() {
            let url = try shell.resolve(path)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                output += "ls: cannot access '\(path)': No such file or directory\n"
                continue
            }
            if paths.count > 1, isDirectory.boolValue {
                output += (index > 0 ? "\n" : "") + "\(path):\n"
            }
            var names = isDirectory.boolValue
                ? try fileManager.contentsOfDirectory(atPath: url.path)
                : [url.lastPathComponent]
            names = names
                .filter { !$0.hasPrefix(".termex-demo") }
                .filter { showAll || !$0.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let base = isDirectory.boolValue ? url : url.deletingLastPathComponent()
            if long {
                if isDirectory.boolValue { output += "total \(names.count * 4)\n" }
                if showAll, isDirectory.boolValue {
                    names = [".", ".."] + names
                }
                for name in names {
                    let childURL = name == "." ? base : name == ".." ? base.deletingLastPathComponent() : base.appendingPathComponent(name)
                    let attrs = (try? DemoServer.attributes(for: childURL))
                        ?? SFTPFileAttributes(size: 4096, permissions: 0o040755, mtime: UInt32(Date().timeIntervalSince1970))
                    output += Self.longListingLine(name: colored(name, attrs: attrs), attrs: attrs, formatter: formatter, humanSizes: human) + "\n"
                }
            } else if !names.isEmpty {
                output += names.map { name in
                    let attrs = try? DemoServer.attributes(for: base.appendingPathComponent(name))
                    return attrs.map { colored(name, attrs: $0) } ?? name
                }.joined(separator: "  ") + "\n"
            }
        }
        return output
    }

    static func listingDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM dd HH:mm"
        return formatter
    }

    static func longListingLine(
        name: String,
        attrs: SFTPFileAttributes,
        formatter: DateFormatter,
        humanSizes: Bool = false
    ) -> String {
        let permissions = attrs.permissions ?? 0o100644
        let isDirectory = permissions & 0o170000 == 0o040000
        let symbols = ["r", "w", "x"]
        var mode = isDirectory ? "d" : "-"
        for shift in stride(from: 6, through: 0, by: -3) {
            for (bit, symbol) in symbols.enumerated() {
                mode += permissions & (UInt32(4 >> bit) << UInt32(shift)) != 0 ? symbol : "-"
            }
        }
        let size = isDirectory ? 4096 : (attrs.size ?? 0)
        let sizeText = humanSizes ? humanSize(size) : String(size)
        let date = Date(timeIntervalSince1970: TimeInterval(attrs.mtime ?? 0))
        // Narrower than GNU ls (no link count or group) so lines fit a phone.
        return "\(mode) demo \(String(repeating: " ", count: max(0, 6 - sizeText.count)))\(sizeText) \(formatter.string(from: date)) \(name)"
    }

    private static func humanSize(_ bytes: UInt64) -> String {
        let units = ["", "K", "M", "G"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return unit == 0 ? "\(bytes)" : String(format: value < 10 ? "%.1f%@" : "%.0f%@", value, units[unit])
    }

    private func colored(_ name: String, attrs: SFTPFileAttributes) -> String {
        let permissions = attrs.permissions ?? 0
        if permissions & 0o170000 == 0o040000 {
            return "\u{1B}[1;34m\(name)\u{1B}[0m"
        }
        if permissions & 0o111 != 0 {
            return "\u{1B}[1;32m\(name)\u{1B}[0m"
        }
        if name.hasSuffix(".gz") || name.hasSuffix(".tar") || name.hasSuffix(".zip") {
            return "\u{1B}[1;31m\(name)\u{1B}[0m"
        }
        return name
    }

    private func readText(_ path: String, in shell: LocalTerminalSession) throws -> String {
        let url = try shell.resolve(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw DemoServerError.noSuchFile(path)
        }
        guard !isDirectory.boolValue else {
            throw DemoShellError.isDirectory(path)
        }
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    private func headTail(_ command: String, _ args: [String], in shell: LocalTerminalSession) throws -> String {
        var count = 10
        var files: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "-n" {
                guard index + 1 < args.count else { throw DemoShellError.missingArgument("n") }
                count = try lineCount(args[index + 1])
                index += 2
                continue
            }
            if arg == "-f" {
                index += 1
                continue
            }
            let digits = arg.dropFirst()
            if arg.hasPrefix("-"), digits.contains(where: \.isNumber), digits.allSatisfy({ "+-0123456789".contains($0) }) {
                count = try lineCount(String(digits))
            } else {
                files.append(arg)
            }
            index += 1
        }
        guard let file = files.first else { throw DemoShellError.missingOperand(command) }
        var lines = try readText(file, in: shell).components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let selected = command == "head" ? lines.prefix(count) : lines.suffix(count)
        return selected.joined(separator: "\n") + (selected.isEmpty ? "" : "\n")
    }

    /// `prefix` and `suffix` stop the app on a negative count, so refuse it here.
    private func lineCount(_ text: String) throws -> Int {
        guard let count = Int(text), count >= 0 else { throw DemoShellError.invalidLineCount(text) }
        return count
    }

    private func wc(_ args: [String], in shell: LocalTerminalSession) throws -> String {
        let files = args.filter { !$0.hasPrefix("-") }
        guard !files.isEmpty else { throw DemoShellError.missingOperand("wc") }
        return try files.map { file in
            let text = try readText(file, in: shell)
            let lines = text.count { $0 == "\n" }
            if args.contains("-l") { return "\(lines) \(file)" }
            let words = text.split(whereSeparator: \.isWhitespace).count
            return "\(lines) \(words) \(text.utf8.count) \(file)"
        }.joined(separator: "\n") + "\n"
    }

    private func grep(_ args: [String], in shell: LocalTerminalSession) throws -> String {
        let ignoreCase = args.contains("-i")
        let operands = args.filter { !$0.hasPrefix("-") }
        guard operands.count >= 2 else { throw DemoShellError.missingOperand("grep") }
        let pattern = operands[0]
        let files = operands.dropFirst()
        var output = ""
        for file in files {
            for line in try readText(file, in: shell).components(separatedBy: "\n") where !line.isEmpty {
                let match = ignoreCase
                    ? line.range(of: pattern, options: .caseInsensitive)
                    : line.range(of: pattern)
                guard let match else { continue }
                let prefix = files.count > 1 ? "\u{1B}[35m\(file)\u{1B}[36m:\u{1B}[0m" : ""
                output += prefix + line.replacingCharacters(in: match, with: "\u{1B}[1;31m\(line[match])\u{1B}[0m") + "\n"
            }
        }
        return output
    }

    private func copyOrMove(_ args: [String], move: Bool, in shell: LocalTerminalSession) throws -> String {
        let operands = args.filter { !$0.hasPrefix("-") }
        let command = move ? "mv" : "cp"
        guard operands.count == 2 else { throw DemoShellError.missingOperand(command) }
        let source = try shell.resolve(operands[0])
        guard fileManager.fileExists(atPath: source.path) else {
            throw DemoServerError.noSuchFile(operands[0])
        }
        var destination = try shell.resolve(operands[1])
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue {
            destination.appendPathComponent(source.lastPathComponent)
        }
        // Refuse before anything is touched: these targets are the source, lie
        // inside it or contain it, so replacing them would destroy the source.
        if encloses(source, destination) {
            throw encloses(destination, source)
                ? DemoShellError.sameFile(operands[0], operands[1])
                : DemoShellError.intoItself(operands[0], operands[1])
        }
        if encloses(destination, source) {
            throw DemoShellError.containsSource(operands[0], operands[1])
        }
        guard isFolder(destination.deletingLastPathComponent()) else {
            throw DemoServerError.noSuchFile(operands[1])
        }

        do {
            if move {
                try place(source, at: destination)
            } else {
                // Copy completely before the existing target is replaced.
                let staged = hiddenSibling(of: destination)
                do {
                    try fileManager.copyItem(at: source, to: staged)
                    try place(staged, at: destination)
                } catch {
                    discard(staged)
                    throw error
                }
            }
        } catch {
            throw DemoShellError.failed(move ? "move" : "copy", operands[0], operands[1], error)
        }
        return ""
    }

    /// Moves `item` to `destination`. One rename replaces an existing file. A
    /// folder cannot be replaced that way, so it is set aside first and put
    /// back when the move fails.
    private func place(_ item: URL, at destination: URL) throws {
        guard fileManager.fileExists(atPath: destination.path) else {
            try fileManager.moveItem(at: item, to: destination)
            return
        }
        guard isFolder(item) || isFolder(destination) else {
            guard rename(item.path, destination.path) == 0 else {
                let code = errno
                throw code == EACCES || code == EPERM
                    ? CocoaError(.fileWriteNoPermission)
                    : POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            return
        }
        let setAside = hiddenSibling(of: destination)
        try fileManager.moveItem(at: destination, to: setAside)
        do {
            try fileManager.moveItem(at: item, to: destination)
        } catch {
            try? fileManager.moveItem(at: setAside, to: destination)
            throw error
        }
        discard(setAside)
    }

    /// Removes a hidden item, also when it holds read-only folders. Left behind,
    /// it would take up space that neither `ls` nor the file browser shows.
    private func discard(_ url: URL) {
        guard (try? fileManager.removeItem(at: url)) == nil else { return }
        unlockFolders(in: url)
        try? fileManager.removeItem(at: url)
    }

    private func unlockFolders(in url: URL) {
        // The type is that of a link itself, so nothing outside is changed.
        let type = try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeDirectory else { return }
        try? fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: url.path)
        for name in (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? [] {
            unlockFolders(in: url.appendingPathComponent(name))
        }
    }

    private func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// A free name in the same folder. `ls` and the file browser hide the prefix.
    private func hiddenSibling(of url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".termex-demo-\(UUID().uuidString)")
    }

    /// Whether `url` is `item` itself or lies inside it. Compares file numbers,
    /// because two spellings can name one file on a case-insensitive volume.
    private func encloses(_ item: URL, _ url: URL) -> Bool {
        guard let itemID = fileID(item) else { return false }
        var current = url.standardizedFileURL
        while current.path != "/" {
            if fileID(current) == itemID { return true }
            current.deleteLastPathComponent()
        }
        return false
    }

    private func fileID(_ url: URL) -> [UInt64]? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let volume = attributes[.systemNumber] as? NSNumber,
              let file = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return [volume.uint64Value, file.uint64Value]
    }

    private func removeRecursive(_ args: [String], in shell: LocalTerminalSession) throws -> String {
        let operands = args.filter { !$0.hasPrefix("-") }
        guard !operands.isEmpty else { throw DemoShellError.missingOperand("rm") }
        for operand in operands {
            let url = try shell.resolve(operand)
            guard url.path != DemoServer.homeURL.standardizedFileURL.path,
                  url.path.hasPrefix(DemoServer.homeURL.standardizedFileURL.path + "/") else {
                throw DemoServerError.permissionDenied(operand)
            }
            guard fileManager.fileExists(atPath: url.path) else {
                throw DemoServerError.noSuchFile(operand)
            }
            try fileManager.removeItem(at: url)
        }
        return ""
    }

    private func rmdir(_ args: [String], in shell: LocalTerminalSession) throws -> String {
        guard !args.isEmpty else { throw DemoShellError.missingOperand("rmdir") }
        for arg in args {
            let url = try shell.resolve(arg)
            guard try fileManager.contentsOfDirectory(atPath: url.path).isEmpty else {
                throw DemoServerError.notEmpty(arg)
            }
            try fileManager.removeItem(at: url)
        }
        return ""
    }

    private func chmod(_ args: [String], in shell: LocalTerminalSession) throws -> String {
        guard args.count >= 2 else { throw DemoShellError.missingOperand("chmod") }
        let mode = args[0]
        for file in args.dropFirst() {
            let url = try shell.resolve(file)
            let current = (try fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644
            let updated: UInt32
            if let octal = UInt32(mode, radix: 8) {
                updated = octal
            } else if mode == "+x" || mode == "u+x" || mode == "a+x" {
                updated = current | (mode == "u+x" ? 0o100 : 0o111)
            } else if mode == "-x" || mode == "a-x" {
                updated = current & ~0o111
            } else {
                throw DemoShellError.invalidMode(mode)
            }
            try fileManager.setAttributes([.posixPermissions: NSNumber(value: updated)], ofItemAtPath: url.path)
        }
        return ""
    }

    private struct Redirect {
        var command: String
        var path: String
        var append: Bool
    }

    private func redirection(in line: String) -> Redirect? {
        for (marker, append) in [(">>", true), (">", false)] {
            guard let range = line.range(of: marker) else { continue }
            let command = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let path = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !command.isEmpty, !path.isEmpty else { return nil }
            return Redirect(command: command, path: path, append: append)
        }
        return nil
    }

    private func write(_ redirect: Redirect, in shell: LocalTerminalSession) -> String {
        let output: String
        switch run(redirect.command, in: shell) {
        case .output(let text), .exit(let text):
            output = text
        }
        do {
            let url = try shell.resolve(redirect.path)
            guard fileManager.fileExists(atPath: url.deletingLastPathComponent().path) else {
                return "bash: \(redirect.path): No such file or directory\n"
            }
            var data = redirect.append ? try contentsToExtend(at: url) : Data()
            data.append(Data(output.utf8))
            try data.write(to: url, options: .atomic)
            return ""
        } catch {
            return "bash: \(redirect.path): \(error.localizedDescription)\n"
        }
    }

    /// What an append adds to. Only a missing file counts as empty: after any
    /// other read error the write would replace text that nobody has read.
    private func contentsToExtend(at url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return Data()
        }
    }

    // MARK: - System

    private var help: String {
        """
        Termex demo server. This shell is simulated on your device; nothing leaves it.

          Files     ls [-la]  cd  pwd  cat  head  tail  grep  wc  touch  mkdir  cp  mv  rm  chmod
          Output    echo text > file.txt   (then open Files in the toolbar to see it)
          System    uname -a  uptime  df -h  free -h  ps  top  systemctl status nginx
          Projects  git status  ./scripts/deploy.sh staging  ./scripts/backup.sh
          Web       curl localhost:3000   (start the 8080 forward in Forwards to preview it)
          Session   tmux ls  clear  exit

        """
    }

    private var uptime: String {
        let elapsed = Int(Date().timeIntervalSince(bootDate))
        let days = elapsed / 86_400
        let hours = (elapsed % 86_400) / 3_600
        let minutes = (elapsed % 3_600) / 60
        return " \(timeString(Date())):00 up \(days) days, \(hours):\(String(format: "%02d", minutes)),  1 user,  load average: 0.08, 0.06, 0.02"
    }

    private func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private var df: String {
        """
        Filesystem      Size  Used Avail Use% Mounted on
        /dev/vda1        39G   16G   23G  42% /
        tmpfs           1.9G     0  1.9G   0% /dev/shm
        /dev/vda15      105M  6.1M   99M   6% /boot/efi

        """
    }

    private var free: String {
        """
                       total        used        free      shared  buff/cache   available
        Mem:           3.8Gi       1.2Gi       1.1Gi        12Mi       1.5Gi       2.4Gi
        Swap:          2.0Gi          0B       2.0Gi

        """
    }

    private var ps: String {
        """
            PID TTY          TIME CMD
           1182 pts/0    00:00:00 bash
            911 ?        00:01:12 nginx
            934 ?        00:04:51 python3 server.py
           1204 pts/0    00:00:00 ps

        """
    }

    private var top: String {
        """
        top - \(uptime.trimmingCharacters(in: .whitespaces))
        Tasks: 112 total,   1 running, 111 sleeping,   0 stopped,   0 zombie
        %Cpu(s):  3.1 us,  1.0 sy,  0.0 ni, 95.6 id,  0.2 wa,  0.0 hi,  0.1 si
        MiB Mem :   3891.2 total,   1126.4 free,   1228.9 used,   1535.9 buff/cache

            PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
            934 demo      20   0  412816  61240  14336 S   2.3   1.5   4:51.07 python3
            911 www-data  20   0   55220   6012   4352 S   0.7   0.2   1:12.40 nginx
              1 root      20   0  168020  13184   8448 S   0.0   0.3   0:09.11 systemd
        (snapshot: interactive top is not simulated)

        """
    }

    private func systemctl(_ args: [String]) -> String {
        let unit = args.last(where: { !$0.hasPrefix("-") && $0 != "status" }) ?? "nginx"
        guard args.first == "status" || args.count == 1 else {
            return "Demo mode: services can be inspected with 'systemctl status \(unit)' but not changed.\n"
        }
        return """
        \u{1B}[1;32m●\u{1B}[0m \(unit).service - \(unit == "nginx" ? "A high performance web server and a reverse proxy server" : unit)
             Loaded: loaded (/lib/systemd/system/\(unit).service; enabled; preset: enabled)
             Active: \u{1B}[1;32mactive (running)\u{1B}[0m since \(bootDate.formatted(date: .abbreviated, time: .shortened)); 14 days ago
           Main PID: 911 (\(unit))
              Tasks: 3 (limit: 4557)
             Memory: 6.2M

        """
    }

    private func tmux(_ args: [String]) -> String {
        switch args.first {
        case "ls", "list-sessions":
            return "main: 2 windows (created \(bootDate.formatted(date: .abbreviated, time: .shortened)))\n"
        case "attach", "a", "attach-session", "new", "new-session":
            return "Termex resumes tmux sessions for you: enable Persistent tmux in the server settings.\n"
        default:
            return "usage: tmux ls\n"
        }
    }

    private func git(_ args: [String], in shell: LocalTerminalSession) -> String {
        guard shell.currentDirectoryPath.hasPrefix("~/projects") else {
            return "fatal: not a git repository (or any of the parent directories): .git\n"
        }
        switch args.first {
        case "status":
            return "On branch main\nYour branch is up to date with 'origin/main'.\n\nnothing to commit, working tree clean\n"
        case "log":
            return """
            \u{1B}[33mcommit 4f2a9c1\u{1B}[0m (HEAD -> main, origin/main)
            Author: Demo <demo@\(DemoServer.hostname)>
                Tighten cache headers for static assets

            \u{1B}[33mcommit 9b81e07\u{1B}[0m
            Author: Demo <demo@\(DemoServer.hostname)>
                Add health endpoint

            """
        case "branch":
            return "* \u{1B}[32mmain\u{1B}[0m\n  staging\n"
        default:
            return "Demo mode supports git status, git log and git branch.\n"
        }
    }

    private func curl(_ args: [String]) -> String {
        guard let target = args.last(where: { !$0.hasPrefix("-") }) else {
            return "curl: try 'curl localhost:3000'\n"
        }
        if target.contains("localhost") || target.contains("127.0.0.1") {
            return String(decoding: DemoServerContent.webPage, as: UTF8.self)
        }
        return "curl: (6) Could not resolve host: \(target) (the demo server has no outbound network)\n"
    }

    private func ping(_ args: [String]) -> String {
        let host = args.last(where: { !$0.hasPrefix("-") }) ?? "localhost"
        guard host == "localhost" || host == "127.0.0.1" || host == DemoServer.machineName else {
            return "ping: \(host): the demo server has no outbound network\n"
        }
        return """
        PING \(host) (127.0.0.1) 56(84) bytes of data.
        64 bytes from 127.0.0.1: icmp_seq=1 ttl=64 time=0.041 ms
        64 bytes from 127.0.0.1: icmp_seq=2 ttl=64 time=0.052 ms
        64 bytes from 127.0.0.1: icmp_seq=3 ttl=64 time=0.047 ms

        --- \(host) ping statistics ---
        3 packets transmitted, 3 received, 0% packet loss, time 2003ms

        """
    }

    private func script(_ command: String, _ args: [String], in shell: LocalTerminalSession) throws -> String {
        let path = (command == "bash" || command == "sh") ? (args.first ?? "") : command
        let rest = (command == "bash" || command == "sh") ? Array(args.dropFirst()) : args
        guard !path.isEmpty else {
            return "Interactive sub-shells are not simulated. Run a script, e.g. ./scripts/deploy.sh staging\n"
        }
        let url = try shell.resolve(path)
        guard fileManager.fileExists(atPath: url.path) else {
            throw DemoServerError.noSuchFile(path)
        }
        switch url.lastPathComponent {
        case "deploy.sh":
            let target = rest.first ?? "staging"
            return """
            \u{1B}[36m==>\u{1B}[0m Deploying website to \(target)
            \u{1B}[36m==>\u{1B}[0m Building assets... done (1.8s)
            \u{1B}[36m==>\u{1B}[0m Uploading 14 files... done
            \u{1B}[36m==>\u{1B}[0m Reloading nginx... done
            \u{1B}[32m✔\u{1B}[0m Deployed 4f2a9c1 to \(target) (simulated)

            """
        case "backup.sh":
            let stamp = Date().formatted(.iso8601.year().month().day())
            let destination = DemoServer.homeURL.appendingPathComponent("backups/site-backup-\(stamp).tar.gz")
            if !fileManager.fileExists(atPath: destination.path) {
                guard fileManager.fileExists(atPath: destination.deletingLastPathComponent().path) else {
                    throw DemoServerError.noSuchFile("~/backups")
                }
                // Atomic, so that a failed write leaves no partial archive that
                // the next run would take for a finished one.
                try DemoServerContent.archive(seed: 7, size: 768 * 1024).write(to: destination, options: .atomic)
            }
            return """
            Creating backups/site-backup-\(stamp).tar.gz
            \u{1B}[32m✔\u{1B}[0m Backup complete (768K). Open Files > backups to download it.

            """
        default:
            return "\(path): demo mode runs only the sample scripts in ~/scripts.\n"
        }
    }

    private var neofetch: String {
        """
        \u{1B}[1;36mdemo\u{1B}[0m@\u{1B}[1;36m\(DemoServer.machineName)\u{1B}[0m
        ----------------
        OS: Ubuntu 24.04 LTS aarch64 (simulated)
        Kernel: 6.8.0-45-generic
        Uptime: 14 days, 22 hours
        Shell: bash 5.2
        Terminal: Termex
        Memory: 1228MiB / 3891MiB

        """
    }
}

private enum DemoShellError: LocalizedError {
    case missingOperand(String)
    case isDirectory(String)
    case invalidMode(String)
    case sameFile(String, String)
    case intoItself(String, String)
    case containsSource(String, String)
    case failed(String, String, String, Error)
    case invalidLineCount(String)
    case missingArgument(String)

    var errorDescription: String? {
        switch self {
        case .missingOperand(let command):
            return "\(command): missing operand"
        case .isDirectory(let path):
            return "\(path): Is a directory"
        case .invalidMode(let mode):
            return "invalid mode: '\(mode)'"
        case .sameFile(let source, let target):
            return "'\(source)' and '\(target)' are the same file"
        case .intoItself(let source, let target):
            return "'\(source)' cannot go into itself at '\(target)'"
        case .containsSource(let source, let target):
            return "'\(source)' cannot replace a folder in '\(target)' that contains it"
        case .failed(let action, let source, let target, let error):
            let code = (error as? CocoaError)?.code
            let reason = code == .fileReadNoPermission || code == .fileWriteNoPermission
                ? "Permission denied"
                : error.localizedDescription
            return "cannot \(action) '\(source)' to '\(target)': \(reason)"
        case .invalidLineCount(let count):
            return "invalid number of lines: '\(count)'"
        case .missingArgument(let option):
            return "option requires an argument -- '\(option)'"
        }
    }
}
