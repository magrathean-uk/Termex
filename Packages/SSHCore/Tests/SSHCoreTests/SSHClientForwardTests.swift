import Foundation
import NIOCore
import NIOPosix
@testable import SSHCore
import XCTest

/// Port forwards with real listeners, a loopback SSH server and data in both directions.
final class SSHClientForwardTests: XCTestCase {
    private let auth = SSHAuthentication.password(LoopbackSSHServer.password)

    private func makeClient(_ server: LoopbackSSHServer) async -> SSHClient {
        let client = SSHClient()
        await client.setHostKeyValidator(PinnedHostKeys(server))
        return client
    }

    func testALocalForwardCarriesDataAndEndsWithItsConnection() async throws {
        let server = try await LoopbackSSHServer.start()
        let echo = try await EchoServer.start()
        let client = await makeClient(server)
        let forward = SSHForward(
            kind: .local, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: echo.port
        )

        let handle = try await client.startForward(on: server.host, auth: auth, forward: forward)
        let port = try XCTUnwrap(handle.boundPort)
        // More than fits into one SSH packet.
        let text = String(repeating: "forward ", count: 20_000)
        let answer = try await sendAndReceive(text, port: port)
        XCTAssertEqual(answer, text)
        let isActive = await client.isForwardActive(handle)
        XCTAssertTrue(isActive)

        await client.setNetworkConnectionsAllowed(false)
        let late = try? await sendAndReceive("late", port: port)
        XCTAssertNil(late, "the listener must close with its connection")
        let isActiveAfterwards = await client.isForwardActive(handle)
        XCTAssertFalse(isActiveAfterwards)
        try await client.shutdown()
        try await echo.stop()
        try await server.stop()
    }

    func testARemoteForwardCarriesDataUntilItIsStopped() async throws {
        let server = try await LoopbackSSHServer.start()
        let echo = try await EchoServer.start()
        let client = await makeClient(server)
        let forward = SSHForward(
            kind: .remote, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: echo.port
        )

        let handle = try await client.startForward(on: server.host, auth: auth, forward: forward)
        let port = try XCTUnwrap(handle.boundPort)
        XCTAssertNotEqual(port, 0, "the server chose the port")
        let text = String(repeating: "forward ", count: 20_000)
        let answer = try await sendAndReceive(text, port: port)
        XCTAssertEqual(answer, text)
        let isActive = await client.isForwardActive(handle)
        XCTAssertTrue(isActive)

        await client.stopForward(handle)
        let isActiveAfterwards = await client.isForwardActive(handle)
        XCTAssertFalse(isActiveAfterwards)
        let late = try? await sendAndReceive("late", port: port)
        XCTAssertNil(late, "the server must stop listening")
        try await client.shutdown()
        try await echo.stop()
        try await server.stop()
    }

    /// A Mosh terminal goes on when the SSH connection under its forwards is lost.
    func testAForwardWhoseConnectionIsLostIsInactiveAndGivesItsPortBack() async throws {
        let server = try await LoopbackSSHServer.start()
        let echo = try await EchoServer.start()
        let client = await makeClient(server)
        var forward = SSHForward(
            kind: .local, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: echo.port
        )
        let old = try await client.startForward(on: server.host, auth: auth, forward: forward)
        let port = try XCTUnwrap(old.boundPort)
        let key = ConnectionKey(host: server.host, auth: auth, proxyHops: [], forwardAgent: false, agentProvider: nil)
        // This takes a lease as well, so the connection has another user.
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { throw SSHCoreError.connectionLost }

        connection.closeRoute()
        let isActive = await client.isForwardActive(old)
        XCTAssertFalse(isActive, "an open listener alone carries nothing")

        // Another session has connected again before the old forward is stopped.
        let shell = try await client.openShell(on: server.host, auth: auth)
        await client.stopForward(old)
        forward.bindPort = port
        let new = try await client.startForward(on: server.host, auth: auth, forward: forward)
        let answer = try await sendAndReceive("again", port: port)
        XCTAssertEqual(answer, "again")
        await client.stopForward(new)
        await shell.close()
        try await client.shutdown()
        try await echo.stop()
        try await server.stop()
    }

    /// Sends `text` to a local port and returns as many bytes of the answer.
    private func sendAndReceive(_ text: String, port: Int) async throws -> String {
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let answer = loop.makePromise(of: String.self)
        loop.scheduleTask(in: .seconds(10)) { answer.fail(SSHCoreError.timeout) }
        do {
            let channel = try await ClientBootstrap(group: loop)
                .channelInitializer { channel in
                    channel.pipeline.addHandler(AnswerCollector(expectedBytes: text.utf8.count, answer: answer))
                }
                .connect(host: "127.0.0.1", port: port).get()
            channel.writeAndFlush(ByteBuffer(string: text), promise: nil)
            let received = try await answer.futureResult.get()
            channel.close(promise: nil)
            return received
        } catch {
            answer.fail(error)
            throw error
        }
    }
}

private final class AnswerCollector: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let expectedBytes: Int
    private let answer: EventLoopPromise<String>
    private var received = ByteBuffer()

    init(expectedBytes: Int, answer: EventLoopPromise<String>) {
        self.expectedBytes = expectedBytes
        self.answer = answer
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        received.writeBuffer(&buffer)
        if received.readableBytes >= expectedBytes {
            answer.succeed(String(buffer: received))
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        answer.fail(ChannelError.eof)
        context.fireChannelInactive()
    }
}

/// Sends back what it gets.
private struct EchoServer {
    let listener: Channel
    var port: Int { listener.localAddress?.port ?? 0 }

    static func start() async throws -> EchoServer {
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { $0.pipeline.addHandler(EchoHandler()) }
            .bind(host: "127.0.0.1", port: 0).get()
        return EchoServer(listener: listener)
    }

    func stop() async throws {
        try await listener.close().get()
    }
}

private final class EchoHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        context.writeAndFlush(data, promise: nil)
    }
}
