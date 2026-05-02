import SSHCore
import XCTest
@testable import Termex

final class TerminalTransportRegistryTests: XCTestCase {
    func testRegistryUsesSSHDriverForDefaultTransport() {
        let server = ServerProfile(name: "Prod", hostname: "example.com", username: "deploy")

        let registry = TerminalTransportRegistry(sshTransport: .live)

        XCTAssertEqual(registry.transport(for: server).kind, .ssh)
    }

    func testRegistryChoosesLocalDriverWhenServerRequestsLocalTransport() {
        let server = ServerProfile(name: "Local", hostname: "localhost", username: "local")
        server.connectionTransport = .local

        let registry = TerminalTransportRegistry(sshTransport: .live)

        XCTAssertEqual(registry.transport(for: server).kind, .local)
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

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexTransportRegistryTests")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
