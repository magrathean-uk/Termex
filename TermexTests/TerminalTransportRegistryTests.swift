import SSHCore
import XCTest
@testable import Termex

final class TerminalTransportRegistryTests: XCTestCase {
    func testRegistryUsesSSHDriverForDefaultTransport() {
        let server = ServerProfile(name: "Prod", hostname: "example.com", username: "deploy")

        let registry = TerminalTransportRegistry(sshTransport: .live)

        XCTAssertEqual(registry.transport(for: server).kind, .ssh)
    }

    func testMoshLicenceNoticeNamesAndLinksThePublishedSource() {
        let notice = MoshLicence.notice

        XCTAssertEqual(
            String(notice.characters),
            "Mosh is free software under the GNU General Public License, version 3. Read the licence and get the source at \(MoshLicence.sourceURL.absoluteString)."
        )
        XCTAssertEqual(notice.runs.compactMap(\.link), [MoshLicence.sourceURL])
        XCTAssertEqual(MoshLicence.sourceURL.host(), "github.com")
        XCTAssertTrue(MoshLicence.sourceURL.lastPathComponent.hasPrefix("mosh-source-"))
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

    func testMoshDriverRejectsNonUTF8BeforeStartingBootstrap() async {
        let driver = MoshTerminalTransportDriver()
        let context = TerminalTransportContext(
            server: ServerSnapshot(server: ServerProfile(name: "Mosh", hostname: "example.com", username: "deploy")),
            connectionPlan: nil,
            terminalSize: TerminalTransportSize(columns: 80, rows: 24),
            runtimeSettings: TerminalRuntimeSettings(textEncoding: .isoLatin1)
        )

        do {
            _ = try await driver.open(context: context, progress: nil)
            XCTFail("Expected Mosh UTF-8 rejection")
        } catch let error as MoshTransportError {
            XCTAssertEqual(error, .requiresUTF8)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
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

    func testMoshDriverBootstrapsRemoteServerWhenClientCoreIsInjected() async throws {
        let server = ServerProfile(name: "Mosh", hostname: "example.com", username: "deploy")
        server.connectionTransport = .mosh
        let executor = RecordingMoshCommandExecutor(
            result: RemoteCommandResult(
                stdout: Data("MOSH CONNECT 60012 abcDEF+/=\n".utf8),
                stderr: Data(),
                exitStatus: 0
            )
        )
        let expectedOutput = [UInt8]("ready\r\n".utf8)
        let driver = MoshTerminalTransportDriver(
            clientCoreFactory: { connectInfo, terminalSize in
                XCTAssertEqual(connectInfo, MoshConnectInfo(serverAddress: "example.com", udpPort: 60012, sessionKey: "abcDEF+/="))
                XCTAssertEqual(terminalSize, TerminalTransportSize(columns: 100, rows: 30))
                return StaticTerminalTransportSession(outputBytes: expectedOutput)
            },
            commandExecutorFactory: { _ in executor },
            addressResolver: { $0 }
        )

        let session = try await driver.open(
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
                    report: ConnectionReport(serverName: "Mosh"),
                    unlockFailures: []
                ),
                terminalSize: TerminalTransportSize(columns: 100, rows: 30),
                runtimeSettings: TerminalRuntimeSettings(textEncoding: .utf8)
            ),
            progress: nil
        )

        let command = await executor.lastCommand
        XCTAssertTrue(command?.contains("mosh-server new") == true)
        var iterator = session.output.makeAsyncIterator()
        let output = await iterator.next()
        XCTAssertEqual(output, expectedOutput)
    }

    /// Over a jump host the start on the server would work and the terminal would stay empty.
    func testMoshIsRefusedBehindAJumpHostBeforeAnythingRunsOnTheServer() async {
        let executor = RecordingMoshCommandExecutor(
            result: RemoteCommandResult(stdout: Data(), stderr: Data(), exitStatus: 0)
        )
        let driver = MoshTerminalTransportDriver(
            clientCoreFactory: { _, _ in StaticTerminalTransportSession(outputBytes: []) },
            commandExecutorFactory: { _ in executor },
            addressResolver: { $0 }
        )
        let jumpHost = SSHHost(hostname: "jump.example.com", port: 22, username: "deploy")
        do {
            _ = try await driver.open(
                context: TerminalTransportContext(
                    server: ServerSnapshot(server: ServerProfile(name: "Mosh", hostname: "example.com", username: "deploy")),
                    connectionPlan: ConnectionPlan(
                        config: nil,
                        host: SSHHost(hostname: "example.com", port: 22, username: "deploy"),
                        auth: .password("synthetic"),
                        proxyHops: [SSHProxyHop(host: jumpHost, authentication: .password("synthetic"))],
                        forwardAgent: false,
                        agentProvider: nil,
                        keepAliveInterval: nil,
                        report: ConnectionReport(serverName: "Mosh"),
                        unlockFailures: []
                    ),
                    terminalSize: TerminalTransportSize(columns: 80, rows: 24)
                ),
                progress: nil
            )
            XCTFail("Mosh started behind a jump host")
        } catch {
            XCTAssertEqual(error as? MoshBootstrapError, .behindJumpHost)
        }
        let command = await executor.lastCommand
        XCTAssertNil(command)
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

private actor RecordingMoshCommandExecutor: RemoteCommandExecuting {
    private(set) var lastCommand: String?
    let result: RemoteCommandResult

    init(result: RemoteCommandResult) {
        self.result = result
    }

    func execute(_ command: String) async throws -> RemoteCommandResult {
        lastCommand = command
        return result
    }
}

private final class StaticTerminalTransportSession: TerminalTransportSession, @unchecked Sendable {
    let output: AsyncStream<[UInt8]>
    var bannerMessage: String? { nil }

    init(outputBytes: [UInt8]) {
        output = AsyncStream { continuation in
            continuation.yield(outputBytes)
            continuation.finish()
        }
    }

    func send(_ data: Data) async throws {
        _ = data
    }

    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        _ = (columns, rows, pixelWidth, pixelHeight)
    }

    func close() async {}
}
