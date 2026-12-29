import Foundation

final class LocalTerminalSession {
    private let fileManager: FileManager
    private let rootURL: URL
    private let homeURL: URL
    private let shellName: String
    let username: String
    private(set) var currentDirectoryURL: URL
    private let environment: [String: String]

    /// `homeURL` defaults to `rootURL`. When it is a folder inside the root,
    /// `~` maps to it and absolute paths map onto the root, so the sandbox
    /// can look like a whole filesystem.
    init(
        rootURL: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        homeURL: URL? = nil,
        username: String = NSUserName(),
        shellName: String = "termex-local",
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.rootURL = rootURL.standardizedFileURL
        self.homeURL = (homeURL ?? rootURL).standardizedFileURL
        self.currentDirectoryURL = (homeURL ?? rootURL).standardizedFileURL
        self.username = username.isEmpty ? "local" : username
        self.shellName = shellName
        self.environment = [
            "HOME": "~",
            "TERM": "xterm-256color",
            "USER": username.isEmpty ? "local" : username,
            "SHELL": shellName,
        ]
    }

    var currentDirectoryPath: String {
        displayPath(for: currentDirectoryURL)
    }

    func execute(_ line: String) -> String {
        let tokens = splitCommand(line)
        guard let command = tokens.first else { return "" }
        let args = Array(tokens.dropFirst())

        do {
            switch command {
            case "help":
                return help()
            case "clear":
                return "\u{1B}[2J\u{1B}[H"
            case "pwd":
                return "\(currentDirectoryPath)\n"
            case "cd":
                return try cd(args)
            case "ls":
                return try ls(args)
            case "cat":
                return try cat(args)
            case "echo":
                return args.joined(separator: " ") + "\n"
            case "env":
                return environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n") + "\n"
            case "date":
                return Date().formatted(date: .abbreviated, time: .standard) + "\n"
            case "whoami":
                return "\(username)\n"
            case "mkdir":
                return try mkdir(args)
            case "touch":
                return try touch(args)
            case "rm":
                return try rm(args)
            default:
                return "\(shellName): \(command): command not found\n"
            }
        } catch {
            return diagnostic(for: error)
        }
    }

    private func diagnostic(for error: Error) -> String {
        "\(shellName): \(error.localizedDescription)\n"
    }

    private func help() -> String {
        """
        Built-ins: help clear pwd cd ls cat echo env date whoami mkdir touch rm
        Local files stay inside the Termex sandbox.
        """
        + "\n"
    }

    private func cd(_ args: [String]) throws -> String {
        let destination = try resolve(args.first ?? "~")
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw LocalTerminalError.noSuchDirectory(args.first ?? "~")
        }
        currentDirectoryURL = destination
        return ""
    }

    private func ls(_ args: [String]) throws -> String {
        let target = try resolve(args.first ?? ".")
        let names = try fileManager.contentsOfDirectory(atPath: target.path)
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.isEmpty ? "" : names.joined(separator: "\n") + "\n"
    }

    private func cat(_ args: [String]) throws -> String {
        guard !args.isEmpty else { throw LocalTerminalError.missingOperand("cat") }
        // As in a real shell, a file that fails is reported in its place and the others are still read.
        var output = ""
        for arg in args {
            do {
                output += try contents(of: arg)
            } catch {
                output += diagnostic(for: error)
            }
        }
        return output
    }

    private func contents(of arg: String) throws -> String {
        let url = try resolve(arg)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw LocalTerminalError.noSuchFile(arg)
        }
        if isDirectory.boolValue {
            throw LocalTerminalError.isDirectory(arg)
        }
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    private func mkdir(_ args: [String]) throws -> String {
        guard !args.isEmpty else { throw LocalTerminalError.missingOperand("mkdir") }
        for arg in args {
            try fileManager.createDirectory(at: try resolve(arg), withIntermediateDirectories: false)
        }
        return ""
    }

    private func touch(_ args: [String]) throws -> String {
        guard !args.isEmpty else { throw LocalTerminalError.missingOperand("touch") }
        for arg in args {
            let url = try resolve(arg)
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            } else {
                let parent = url.deletingLastPathComponent()
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                    throw LocalTerminalError.noSuchDirectory(displayPath(for: parent))
                }
                // Unlike `createFile`, this says why it failed.
                try Data().write(to: url, options: .withoutOverwriting)
            }
        }
        return ""
    }

    private func rm(_ args: [String]) throws -> String {
        guard !args.isEmpty else { throw LocalTerminalError.missingOperand("rm") }
        for arg in args {
            let url = try resolve(arg)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw LocalTerminalError.noSuchFile(arg)
            }
            if isDirectory.boolValue {
                throw LocalTerminalError.isDirectory(arg)
            }
            try fileManager.removeItem(at: url)
        }
        return ""
    }

    func resolve(_ rawPath: String) throws -> URL {
        let expanded: URL
        if rawPath == "~" || rawPath.hasPrefix("~/") {
            let suffix = rawPath == "~" ? "" : String(rawPath.dropFirst(2))
            expanded = homeURL.appendingPathComponent(suffix)
        } else if rawPath.hasPrefix("/") {
            expanded = rootURL.appendingPathComponent(String(rawPath.drop { $0 == "/" }))
        } else {
            expanded = currentDirectoryURL.appendingPathComponent(rawPath)
        }

        let standardized = expanded.standardizedFileURL
        guard isInsideRoot(standardized) else {
            throw LocalTerminalError.outsideSandbox
        }
        return standardized
    }

    private func isInsideRoot(_ url: URL) -> Bool {
        let rootPath = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    func displayPath(for url: URL) -> String {
        let homePath = homeURL.path
        let path = url.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") {
            return "~/" + path.dropFirst(homePath.count + 1)
        }
        let rootPath = rootURL.path
        guard path.hasPrefix(rootPath + "/") else { return "/" }
        return "/" + path.dropFirst(rootPath.count + 1)
    }

    func splitCommand(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?

        for character in line.trimmingCharacters(in: .whitespacesAndNewlines) {
            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    current.append(character)
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(character)
            }
        }

        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}

private enum LocalTerminalError: LocalizedError {
    case missingOperand(String)
    case noSuchDirectory(String)
    case noSuchFile(String)
    case isDirectory(String)
    case outsideSandbox

    var errorDescription: String? {
        switch self {
        case .missingOperand(let command):
            return "\(command): missing operand"
        case .noSuchDirectory(let path):
            return "\(path): no such directory"
        case .noSuchFile(let path):
            return "\(path): no such file"
        case .isDirectory(let path):
            return "\(path): is a directory"
        case .outsideSandbox:
            return "path stays inside the local sandbox"
        }
    }
}
