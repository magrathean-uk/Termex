import SSHCore
import XCTest
@testable import Termex

final class TerminalTransportRegistryTests: XCTestCase {
    /// Everything the session wrote, however it was split up. The stream ends with the session, so missing
    /// output fails the comparison instead of waiting for ever.
    private func allOutput(closing session: LocalTerminalTransportSession) async -> String {
        await session.close()
        var bytes: [UInt8] = []
        for await chunk in session.output {
            bytes.append(contentsOf: chunk)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func testLocalTransportOutputForInput() async throws {
        let text = "café 東京 👩🏽‍💻"
        let cases: [(name: String, chunks: [Data], output: String)] = [
            ("command", [Data("pwd\r".utf8)], "Termex local terminal\r\n~$ pwd\r\n~\r\n~$ "),
            ("escape sequence", [Data([0x1B, 0x5B, 0x41]), Data("pwd\r".utf8)], "Termex local terminal\r\n~$ pwd\r\n~\r\n~$ "),
            ("split Unicode", "echo \(text)\r".utf8.map { Data([$0]) }, "Termex local terminal\r\n~$ echo \(text)\r\n\(text)\r\n~$ "),
            ("Unicode backspace", [Data("echo café\u{7F}é\r".utf8)], "Termex local terminal\r\n~$ echo café\u{8} \u{8}é\r\ncafé\r\n~$ "),
            ("escape before Unicode", [Data("echo \u{1B}éx \u{1B}[東京y\r".utf8)], "Termex local terminal\r\n~$ echo éx 東京y\r\néx 東京y\r\n~$ ")
        ]
        for test in cases {
            let session = try makeLocalSession()
            for chunk in test.chunks { try await session.send(chunk) }
            let output = await allOutput(closing: session)
            XCTAssertEqual(output, test.output, test.name)
        }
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

    /// A shell on its own folder. It closes before the folder is deleted.
    private func makeLocalSession() throws -> LocalTerminalTransportSession {
        let session = LocalTerminalTransportSession(rootURL: try makeOwnedFolder(), username: "tester")
        addTeardownBlock { await session.close() }
        return session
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
