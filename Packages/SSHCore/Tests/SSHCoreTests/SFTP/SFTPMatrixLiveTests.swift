import Foundation
import XCTest
@preconcurrency import NIOSSH
import SSHCore

final class SFTPMatrixLiveTests: XCTestCase {
    func testExplicitMatrixSelectionOverridesDirectHostConfiguration() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-sftp-matrix-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let keyPath = temporaryDirectory.appendingPathComponent("test-key")
        try "test-key".write(to: keyPath, atomically: true, encoding: .utf8)
        let loginPath = temporaryDirectory.appendingPathComponent("login.json")
        let entries = ["debian", "fedora", "alma", "opensuse"].map { name in
            "\"\(name)\": {\"name\": \"\(name)\", \"host\": \"\(name).example.test\", \"port\": 22, \"password_logins\": [], \"cert_logins\": [{\"username\": \"tester\", \"key\": \"\(keyPath.path)\"}]}"
        }.joined(separator: ",")
        try "{\(entries)}".write(to: loginPath, atomically: true, encoding: .utf8)

        let matrix = try SFTPTestVMMatrix.load(from: [
            "TERMEX_VM_LOGIN_JSON": loginPath.path,
            "TERMEX_VM_LIST": "debian fedora alma opensuse",
            "TERMEX_UI_TEST_LIVE_HOST": "direct.example.test",
            "TERMEX_UI_TEST_LIVE_USERNAME": "direct-user",
            "TERMEX_UI_TEST_KEY_TEXT": "direct-key"
        ])

        XCTAssertEqual(matrix.selectedVMs.map(\.name), ["debian", "fedora", "alma", "opensuse"])
    }

    func testMissingLoginFileSkipsUnlessMatrixIsRequired() {
        XCTAssertThrowsError(try SFTPTestVMMatrix.load(from: [:])) { error in
            XCTAssertTrue(error is XCTSkip, "Optional run must skip, got \(error)")
        }
        XCTAssertThrowsError(try SFTPTestVMMatrix.load(from: ["TERMEX_SFTP_MATRIX_REQUIRED": "1"])) { error in
            XCTAssertTrue(error is SFTPMatrixConfigError, "Required run must fail, got \(error)")
        }
    }

    func testRequiredMatrixRejectsRequestedVMWithoutUsableCredentials() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-sftp-matrix-required-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let keyPath = temporaryDirectory.appendingPathComponent("test-key")
        try "test-key".write(to: keyPath, atomically: true, encoding: .utf8)
        let loginPath = temporaryDirectory.appendingPathComponent("login.json")
        try """
        {
          "debian": {"name": "debian", "host": "debian.example.test", "port": 22, "password_logins": [], "cert_logins": [{"username": "tester", "key": "\(keyPath.path)"}]},
          "fedora": {"name": "fedora", "host": "fedora.example.test", "port": 22, "password_logins": [], "cert_logins": []}
        }
        """.write(to: loginPath, atomically: true, encoding: .utf8)

        var env = [
            "TERMEX_VM_LOGIN_JSON": loginPath.path,
            "TERMEX_VM_LIST": "debian fedora"
        ]
        XCTAssertEqual(try SFTPTestVMMatrix.load(from: env).selectedVMs.map(\.name), ["debian"])

        env["TERMEX_SFTP_MATRIX_REQUIRED"] = "1"
        XCTAssertThrowsError(try SFTPTestVMMatrix.load(from: env)) { error in
            XCTAssertTrue(error is SFTPMatrixConfigError, "Required run must fail, got \(error)")
        }
    }

    func testRoundTripAllConfiguredVMs() async throws {
        let matrix = try SFTPTestVMMatrix.loadFromEnvironment()
        var tested = 0

        for vm in matrix.selectedVMs {
            guard SFTPTestVMMatrix.isReachable(host: vm.host, port: vm.port, timeout: 1) else {
                try SFTPTestVMMatrix.skipOrFail("SFTP VM \(vm.name) not reachable at \(vm.host):\(vm.port).")
                continue
            }

            for sizeMiB in matrix.sizesMiB {
                try await runRoundTrip(vm, sizeMiB: sizeMiB, suffix: "\(sizeMiB)mib")
            }
            try await runSpecialFilenameRoundTrips(vm)
            try await runPermissionDeniedUpload(vm)
            try await runShellInstallIdempotency(vm)
            tested += 1
        }

        if tested == 0 {
            try SFTPTestVMMatrix.skipOrFail("No SFTP VMs were reachable.")
        }
    }

    private func runRoundTrip(_ vm: SFTPTestVM, sizeMiB: Int, suffix: String) async throws {
        let payload = Self.payload(sizeMiB: sizeMiB)
        let remotePath = "/tmp/termex-sftp-matrix-\(suffix)-\(UUID().uuidString).bin"
        let localSource = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-sftp-source-\(UUID().uuidString).bin")
        let localDownload = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-sftp-download-\(UUID().uuidString).bin")

        try payload.write(to: localSource)

        let client = SSHClient()
        await client.setHostKeyValidator(SFTPMatrixAcceptAllHostKeyValidator())
        addTeardownBlock {
            try? FileManager.default.removeItem(at: localSource)
            try? FileManager.default.removeItem(at: localDownload)
            try? await client.shutdown()
        }

        let session = try await client.openSFTP(
            on: SSHHost(hostname: vm.host, port: vm.port, username: vm.username),
            auth: vm.authentication,
            timeouts: SSHConnectionTimeouts(
                transportConnect: 15,
                interactiveHandshake: 30,
                shellChannelOpen: 15
            )
        )
        addTeardownBlock {
            try? await session.remove(path: remotePath)
            await session.close()
        }

        let sftp = SFTPClient(session: session)
        let home = try await sftp.realpath(".")
        XCTAssertFalse(home.isEmpty)

        let uploadStart = Date()
        let uploadHash = try await sftp.upload(localURL: localSource, remotePath: remotePath)
        let uploadElapsed = Date().timeIntervalSince(uploadStart)

        let downloadStart = Date()
        _ = try await sftp.download(remotePath: remotePath, localURL: localDownload)
        let downloadElapsed = Date().timeIntervalSince(downloadStart)

        let verifyStart = Date()
        XCTAssertEqual(try Data(contentsOf: localDownload), payload)
        let remoteHash = try await remoteSHA256(
            remotePath,
            client: client,
            host: SSHHost(hostname: vm.host, port: vm.port, username: vm.username),
            auth: vm.authentication
        )
        XCTAssertEqual(remoteHash, uploadHash)
        let verifyElapsed = Date().timeIntervalSince(verifyStart)

        let sizeMiBValue = Double(payload.count) / 1_048_576
        print(
            String(
                format: "SFTP elapsed vm=%@ upload=%.3fs upload_mib_s=%.2f download=%.3fs download_mib_s=%.2f verify=%.3fs size_mib=%.1f",
                vm.name,
                uploadElapsed,
                sizeMiBValue / max(uploadElapsed, 0.001),
                downloadElapsed,
                sizeMiBValue / max(downloadElapsed, 0.001),
                verifyElapsed,
                sizeMiBValue
            )
        )
    }

    private static func payload(sizeMiB: Int) -> Data {
        let byteCount = max(sizeMiB, 0) * 1_048_576
        var data = Data(count: byteCount)
        data.withUnsafeMutableBytes { buffer in
            guard let bytes = buffer.bindMemory(to: UInt8.self).baseAddress else { return }
            for index in 0..<byteCount {
                bytes[index] = UInt8((index * 31 + 17) & 0xff)
            }
        }
        return data
    }

    private func runSpecialFilenameRoundTrips(_ vm: SFTPTestVM) async throws {
        let names = [
            "space name.txt",
            "single'quote.txt",
            "double\"quote.txt",
            "utf8-árvíztűrő.txt",
            ".leading-dot"
        ]
        let client = SSHClient()
        await client.setHostKeyValidator(SFTPMatrixAcceptAllHostKeyValidator())
        addTeardownBlock {
            try? await client.shutdown()
        }
        let host = SSHHost(hostname: vm.host, port: vm.port, username: vm.username)
        let session = try await client.openSFTP(on: host, auth: vm.authentication)
        addTeardownBlock { await session.close() }
        let sftp = SFTPClient(session: session)

        for name in names {
            let payload = Data("special-\(name)".utf8)
            let remotePath = "/tmp/termex-\(UUID().uuidString)-\(name)"
            let localSource = FileManager.default.temporaryDirectory
                .appendingPathComponent("termex-special-source-\(UUID().uuidString)")
            let localDownload = FileManager.default.temporaryDirectory
                .appendingPathComponent("termex-special-download-\(UUID().uuidString)")
            try payload.write(to: localSource)
            addTeardownBlock {
                try? FileManager.default.removeItem(at: localSource)
                try? FileManager.default.removeItem(at: localDownload)
                try? await session.remove(path: remotePath)
            }

            let uploadHash = try await sftp.upload(localURL: localSource, remotePath: remotePath)
            _ = try await sftp.download(remotePath: remotePath, localURL: localDownload)
            XCTAssertEqual(try Data(contentsOf: localDownload), payload)
            let remoteHash = try await remoteSHA256(remotePath, client: client, host: host, auth: vm.authentication)
            XCTAssertEqual(remoteHash, uploadHash)
        }
    }

    private func runPermissionDeniedUpload(_ vm: SFTPTestVM) async throws {
        let payload = Data("denied".utf8)
        let localSource = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-denied-\(UUID().uuidString)")
        try payload.write(to: localSource)
        let remotePath = "/etc/termex-denied-\(UUID().uuidString)"

        let client = SSHClient()
        await client.setHostKeyValidator(SFTPMatrixAcceptAllHostKeyValidator())
        addTeardownBlock {
            try? FileManager.default.removeItem(at: localSource)
            try? await client.shutdown()
        }
        let session = try await client.openSFTP(
            on: SSHHost(hostname: vm.host, port: vm.port, username: vm.username),
            auth: vm.authentication
        )
        addTeardownBlock { await session.close() }

        do {
            _ = try await SFTPClient(session: session).upload(localURL: localSource, remotePath: remotePath)
            XCTFail("Expected permission denied uploading to \(remotePath)")
        } catch SFTPError.permissionDenied {
            XCTAssertTrue(true)
        } catch SFTPError.serverFailure {
            XCTAssertTrue(true)
        }
    }

    private func runShellInstallIdempotency(_ vm: SFTPTestVM) async throws {
        let client = SSHClient()
        await client.setHostKeyValidator(SFTPMatrixAcceptAllHostKeyValidator())
        let host = SSHHost(hostname: vm.host, port: vm.port, username: vm.username)
        addTeardownBlock {
            try? await client.shutdown()
        }

        let marker = "# termex-osc7-v1"
        let rcPath = "/tmp/termex-shell-\(UUID().uuidString).rc"
        let snippet = """
        \(marker)
        printf 'termex-osc7'
        """
        let installCommand = """
        set -e
        TARGET=\(shellEscape(rcPath))
        touch "$TARGET"
        if ! grep -q \(shellEscape(marker)) "$TARGET" 2>/dev/null; then
          printf '\\n%s\\n' \(shellEscape(snippet)) >> "$TARGET"
        fi
        grep -c \(shellEscape(marker)) "$TARGET"
        """
        let escapedRCPath = shellEscape(rcPath)
        addTeardownBlock {
            _ = try? await client.executeCommand("rm -f \(escapedRCPath)", on: host, auth: vm.authentication)
        }

        _ = try await client.executeCommand(installCommand, on: host, auth: vm.authentication)
        let second = try await client.executeCommand(installCommand, on: host, auth: vm.authentication)
        XCTAssertEqual(
            String(data: second.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            "1"
        )
    }

    private func remoteSHA256(
        _ path: String,
        client: SSHClient,
        host: SSHHost,
        auth: SSHAuthentication
    ) async throws -> String {
        let command = "sha256sum -- \(shellEscape(path)) 2>/dev/null || shasum -a 256 -- \(shellEscape(path)) 2>/dev/null"
        let result = try await client.executeCommand(command, on: host, auth: auth)
        XCTAssertEqual(result.exitStatus, 0, String(data: result.stderr, encoding: .utf8) ?? "")
        let output = String(data: result.stdout, encoding: .utf8) ?? ""
        guard let hash = output.split(whereSeparator: \.isWhitespace).first.map(String.init) else {
            XCTFail("No remote hash output")
            return ""
        }
        return hash
    }

    private func shellEscape(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

private struct SFTPTestVM: Sendable {
    let name: String
    let host: String
    let port: Int
    let username: String
    let authentication: SSHAuthentication
}

private enum SFTPTestVMMatrix {
    static var sizeMiB: Int {
        Int(ProcessInfo.processInfo.environment["TERMEX_SFTP_MATRIX_SIZE_MIB"] ?? "16") ?? 16
    }

    static var sizesMiB: [Int] {
        let raw = ProcessInfo.processInfo.environment["TERMEX_SFTP_MATRIX_SIZES_MIB"]
            ?? ProcessInfo.processInfo.environment["TERMEX_SFTP_MATRIX_SIZE_MIB"]
            ?? "0 1 16 100"
        let sizes = raw
            .split { $0 == " " || $0 == "," }
            .compactMap { Int($0) }
        return sizes.isEmpty ? [16] : sizes
    }

    static func loadFromEnvironment() throws -> (selectedVMs: [SFTPTestVM], sizesMiB: [Int]) {
        try load(from: ProcessInfo.processInfo.environment)
    }

    static func load(from env: [String: String]) throws -> (selectedVMs: [SFTPTestVM], sizesMiB: [Int]) {
        let matrixRequested = env["TERMEX_VM_LIST"] != nil
        if !matrixRequested, let direct = directVM(from: env) {
            return ([direct], sizesMiB)
        }

        guard let loginPath = env["TERMEX_VM_LOGIN_JSON"], FileManager.default.fileExists(atPath: loginPath) else {
            throw unavailable("Set TERMEX_VM_LOGIN_JSON or TERMEX_UI_TEST_LIVE_* for SFTP live matrix.", env: env)
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: loginPath))
        let entries = try JSONDecoder().decode([String: LoginEntry].self, from: data)
        let selectedNames = (env["TERMEX_VM_LIST"] ?? "debian")
            .split(separator: " ")
            .map(String.init)

        var missingNames: [String] = []
        let vms = selectedNames.compactMap { name -> SFTPTestVM? in
            guard let entry = entries[name] else {
                missingNames.append(name)
                return nil
            }
            if let keyLogin = entry.certLogins.last,
               let keyText = try? String(contentsOfFile: keyLogin.key, encoding: .utf8) {
                return SFTPTestVM(
                    name: name,
                    host: entry.host,
                    port: entry.port,
                    username: keyLogin.username,
                    authentication: .keys([SSHKeyMaterial(keyData: Data(keyText.utf8))])
                )
            }
            guard let passwordLogin = entry.passwordLogins.last else { return nil }
            return SFTPTestVM(
                name: name,
                host: entry.host,
                port: entry.port,
                username: passwordLogin.username,
                authentication: .password(passwordLogin.password)
            )
        }

        guard missingNames.isEmpty else {
            throw SFTPMatrixConfigError.missingVMs(requested: selectedNames, missing: missingNames)
        }
        guard !vms.isEmpty else {
            throw unavailable("No usable SFTP VM credentials found in \(loginPath).", env: env)
        }
        // A required run must not pass while a requested VM was silently left out.
        if isRequired(env), vms.count < selectedNames.count {
            throw unavailable("Some requested SFTP VMs have no usable credentials in \(loginPath).", env: env)
        }

        return (vms, sizesMiB)
    }

    private static func isRequired(_ env: [String: String]) -> Bool {
        env["TERMEX_SFTP_MATRIX_REQUIRED"] == "1"
    }

    private static func unavailable(_ message: String, env: [String: String]) -> Error {
        if isRequired(env) {
            return SFTPMatrixConfigError.requiredMatrixUnavailable(message)
        }
        return XCTSkip(message)
    }

    static func skipOrFail(_ message: String) throws {
        if ProcessInfo.processInfo.environment["TERMEX_SFTP_MATRIX_REQUIRED"] == "1" {
            XCTFail(message)
        } else {
            throw XCTSkip(message)
        }
    }

    static func isReachable(host: String, port: Int, timeout: TimeInterval) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var tv = timeval(
            tv_sec: time_t(timeout),
            tv_usec: suseconds_t((timeout.truncatingRemainder(dividingBy: 1)) * 1_000_000)
        )
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    private static func directVM(from env: [String: String]) -> SFTPTestVM? {
        guard let host = env["TERMEX_UI_TEST_LIVE_HOST"] else { return nil }
        let port = Int(env["TERMEX_UI_TEST_LIVE_PORT"] ?? "22") ?? 22
        if let keyText = env["TERMEX_UI_TEST_KEY_TEXT"],
           let username = env["TERMEX_UI_TEST_LIVE_USERNAME"] {
            return SFTPTestVM(
                name: env["TERMEX_UI_TEST_LIVE_NAME"] ?? host,
                host: host,
                port: port,
                username: username,
                authentication: .keys([SSHKeyMaterial(keyData: Data(keyText.utf8))])
            )
        }
        if let username = env["TERMEX_UI_TEST_PASSWORD_USERNAME"],
           let password = env["TERMEX_UI_TEST_PASSWORD"] {
            return SFTPTestVM(
                name: env["TERMEX_UI_TEST_PASSWORD_NAME_FOR_SERVER"] ?? host,
                host: host,
                port: port,
                username: username,
                authentication: .password(password)
            )
        }
        return nil
    }
}

private enum SFTPMatrixConfigError: LocalizedError {
    case missingVMs(requested: [String], missing: [String])
    case requiredMatrixUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .requiredMatrixUnavailable(let message):
            return message
        case .missingVMs(let requested, let missing):
            return "Requested SFTP VM matrix \(requested.joined(separator: " ")) but missing login entries for \(missing.joined(separator: " "))."
        }
    }
}

private struct LoginEntry: Decodable {
    let name: String
    let host: String
    let port: Int
    let passwordLogins: [PasswordLogin]
    let certLogins: [KeyLogin]

    private enum CodingKeys: String, CodingKey {
        case name
        case host
        case port
        case passwordLogins = "password_logins"
        case certLogins = "cert_logins"
    }
}

private struct PasswordLogin: Decodable {
    let username: String
    let password: String
}

private struct KeyLogin: Decodable {
    let username: String
    let key: String
}

private struct SFTPMatrixAcceptAllHostKeyValidator: SSHHostKeyValidating {
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        _ = host
        _ = key
    }
}
