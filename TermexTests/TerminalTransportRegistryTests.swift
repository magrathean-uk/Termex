import SSHCore
import XCTest
@testable import Termex

final class TerminalTransportRegistryTests: XCTestCase {
    func testRegistryUsesSSHDriverForDefaultTransport() {
        let server = ServerProfile(name: "Prod", hostname: "example.com", username: "deploy")

        let registry = TerminalTransportRegistry(sshTransport: .live)

        XCTAssertEqual(registry.transport(for: server).kind, .ssh)
    }

    func testLocalTransportSessionStreamsPromptAndCommandOutput() async throws {
        let session = LocalTerminalTransportSession(rootURL: try makeRoot(), username: "tester")
        var iterator = session.output.makeAsyncIterator()

        let greeting = await iterator.next()
        try await session.send("pwd\r")
        var chunks: [[UInt8]] = []
        for _ in 0..<6 {
            if let chunk = await iterator.next() {
                chunks.append(chunk)
            }
        }

        XCTAssertEqual(String(decoding: greeting ?? [], as: UTF8.self), "Termex local terminal\r\n~$ ")
        XCTAssertEqual(String(decoding: chunks.flatMap { $0 }, as: UTF8.self), "pwd\r\n~\r\n~$ ")
    }

    func testLocalTransportDropsKnownEscapeSequencesInsteadOfTypingPrintableTail() async throws {
        let session = LocalTerminalTransportSession(rootURL: try makeRoot(), username: "tester")
        var iterator = session.output.makeAsyncIterator()

        _ = await iterator.next()
        try await session.send(Data([0x1B, 0x5B, 0x41]))
        try await session.send("pwd\r")
        var chunks: [[UInt8]] = []
        for _ in 0..<6 {
            if let chunk = await iterator.next() {
                chunks.append(chunk)
            }
        }

        let output = String(decoding: chunks.flatMap { $0 }, as: UTF8.self)
        XCTAssertFalse(output.contains("[A"))
        XCTAssertEqual(output, "pwd\r\n~\r\n~$ ")
    }

    func testLocalTransportPreservesUnicodeAcrossByteBoundaries() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = LocalTerminalTransportSession(rootURL: root, username: "tester")
        let text = "café 東京 👩🏽‍💻"

        for byte in "echo \(text)\r".utf8 {
            try await session.send(Data([byte]))
        }
        await session.close()

        var bytes: [UInt8] = []
        for await chunk in session.output {
            bytes.append(contentsOf: chunk)
        }
        XCTAssertEqual(
            String(decoding: bytes, as: UTF8.self),
            "Termex local terminal\r\n~$ echo \(text)\r\n\(text)\r\n~$ "
        )
    }

    func testLocalTransportBackspaceRemovesWholeUnicodeCharacter() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = LocalTerminalTransportSession(rootURL: root, username: "tester")

        try await session.send("echo café\u{7F}é\r")
        await session.close()

        var bytes: [UInt8] = []
        for await chunk in session.output {
            bytes.append(contentsOf: chunk)
        }
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).hasSuffix("\r\ncafé\r\n~$ "))
    }

    func testLocalTransportRecoversFromEscapeBeforeUnicode() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = LocalTerminalTransportSession(rootURL: root, username: "tester")

        try await session.send("echo \u{1B}éx \u{1B}[東京y\r")
        await session.close()

        var bytes: [UInt8] = []
        for await chunk in session.output {
            bytes.append(contentsOf: chunk)
        }
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).hasSuffix("\r\néx 東京y\r\n~$ "))
    }

    func testInputAfterExitIsNotHandled() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var commands: [String] = []
        let session = LocalTerminalTransportSession(
            shell: LocalTerminalSession(rootURL: root, username: "tester"),
            banner: "",
            prompt: { _ in "$ " },
            commandHandler: { _, command in
                commands.append(command)
                return command == "exit" ? .exit("logout\n") : .output("")
            }
        )

        try await session.send("exit\rtouch late\r")
        try await session.send("pwd\r")

        // The stream ends, so the loop does too.
        var bytes: [UInt8] = []
        for await chunk in session.output {
            bytes.append(contentsOf: chunk)
        }
        XCTAssertEqual(commands, ["exit"])
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "$ exit\r\nlogout\r\n")
    }

    func testServerSavedWithEternalTerminalSaysThatItIsNotSupported() async {
        let server = ServerProfile(name: "ET", hostname: "example.com", username: "deploy")
        server.connectionTransport = .eternalTerminal
        do {
            _ = try await TerminalTransportRegistry(sshTransport: .live).transport(for: server).open(
                context: TerminalTransportContext(
                    server: ServerSnapshot(server: server),
                    connectionPlan: nil,
                    terminalSize: TerminalTransportSize(columns: 80, rows: 24)
                ),
                progress: nil
            )
            XCTFail("Eternal Terminal does not exist")
        } catch {
            XCTAssertEqual(error.localizedDescription, ConnectionTransport.eternalTerminal.unavailableReason())
        }
    }

    /// A server that refuses commands gets one login shell instead, and only then.
    func testSSHDriverOpensALoginShellWhenTheCommandIsRefused() async throws {
        let recorder = OpenedCommandRecorder()
        for command in [nil, "example-command"] {
            let driver = SSHTerminalTransportDriver(transport: recorder.adapter)
            let server = ServerProfile(name: "SSH", hostname: "example.com", username: "deploy")
            do {
                _ = try await driver.open(
                    context: TerminalTransportContext(
                        server: ServerSnapshot(server: server),
                        connectionPlan: ConnectionPlan(
                            config: nil,
                            host: SSHHost(hostname: "example.com", port: 22, username: "deploy"),
                            auth: .password("secret"),
                            proxyHops: [],
                            forwardAgent: false,
                            agentProvider: nil,
                            keepAliveInterval: nil,
                            report: ConnectionReport(serverName: "SSH"),
                            unlockFailures: []
                        ),
                        terminalSize: TerminalTransportSize(columns: 80, rows: 24),
                        command: command
                    ),
                    progress: nil
                )
                XCTFail("the stub opens nothing")
            } catch {
                XCTAssertEqual(error as? SSHRequestRefusedError, .shell)
            }
        }
        let commands = await recorder.commands
        XCTAssertEqual(commands, [nil, "example-command", nil])
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexTransportRegistryTests")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

private actor OpenedCommandRecorder {
    private(set) var commands: [String?] = []

    nonisolated var adapter: SSHTransportAdapter {
        SSHTransportAdapter(
            openShell: { [self] _, _, _, _, _, _, _, _, _, command, _, _ in
                await record(command)
                throw command == nil ? SSHRequestRefusedError.shell : SSHRequestRefusedError.command
            },
            disconnect: { _ in },
            startForward: { _, _, _, _, _, _, _, _ in throw CancellationError() },
            stopForward: { _, _ in },
            checkForward: { _, _ in false },
            setNetworkPolicy: { _ in }
        )
    }

    private func record(_ command: String?) {
        commands.append(command)
    }
}
