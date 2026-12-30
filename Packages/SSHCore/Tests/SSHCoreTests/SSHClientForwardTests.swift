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
        let rebound = try await EchoServer.start(port: port)
        try await rebound.stop()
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
        let rebound = try await EchoServer.start(port: port)
        try await rebound.stop()
        try await client.shutdown()
        try await echo.stop()
        try await server.stop()
    }

    /// A forward can lose its connection while its listener stays open.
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

    func testForwardBindingThatFinishesAfterTeardownReleasesItsPort() async throws {
        let group = MultiThreadedEventLoopGroup.singleton
        let host = SSHHost(hostname: "forward.test", username: "fixture")
        for kind in [SSHForwardKind.local, .dynamic] {
            let connection = SSHConnection(host: host, group: group, parent: nil, forwardAgent: false, agentProvider: nil)
            let bindEntered = XCTestExpectation(description: "The \(kind) listener starts binding")
            let (permission, allowBind) = AsyncStream<Void>.makeStream()
            let bound = group.next().makePromise(of: Int.self)
            let manager = SSHForwardManager(connection: connection) { listener in
                bindEntered.fulfill()
                for await _ in permission {}
                do {
                    let port = try await listener.run()
                    bound.succeed(port)
                    return port
                } catch {
                    bound.fail(error)
                    throw error
                }
            }
            let forward = SSHForward(
                kind: kind, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: 9
            )
            let start = Task {
                if kind == .local { try await manager.startLocalForward(forward) }
                else { try await manager.startDynamicForward(forward) }
            }
            let entered = await XCTWaiter.fulfillment(of: [bindEntered], timeout: 5)
            guard entered == .completed else {
                start.cancel()
                allowBind.finish()
                await manager.stopAll()
                return XCTFail("The listener did not start binding")
            }
            await manager.stopAll()
            allowBind.finish()
            do {
                let handle = try await start.value
                await manager.stopForward(handle)
                XCTFail("The closing connection returned a forward handle")
            } catch SSHCoreError.connectionLost {}
            let port = try await bound.futureResult.get()
            let replacement = try await EchoServer.start(port: port)
            try await replacement.stop()
        }
    }

    // MARK: A server that does not answer

    private let remote = SSHForward(
        kind: .remote, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: 9
    )

    /// A connection that another session uses as well, so that nothing here may close it.
    private func sharedConnection(_ client: SSHClient, to server: LoopbackSSHServer) async throws -> (SSHConnection, SSHShellSession) {
        let shell = try await client.openShell(on: server.host, auth: auth)
        let key = ConnectionKey(host: server.host, auth: auth, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { throw SSHCoreError.connectionLost }
        await client.releaseConnection(key, connectionID: connection.connectionID)
        return (connection, shell)
    }

    func testAStartWithoutAnswerEndsAndCancelsTheListenerThatComesLate() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(server)
        let (connection, shell) = try await sharedConnection(client, to: server)
        let leases = await client.leaseCount(for: connection)
        server.holdForwardAnswers()

        let limits = SSHConnectionTimeouts(transportConnect: 5, interactiveHandshake: 5, shellChannelOpen: 0.3)
        do {
            _ = try await client.startForward(on: server.host, auth: auth, forward: remote, timeouts: limits)
            XCTFail("The start must end without an answer")
        } catch SSHForwardError.noAnswer {}
        XCTAssertEqual(server.connections, 1, "the connection of the other session must stay")
        XCTAssertTrue(connection.isActive)
        let leasesAfterwards = await client.leaseCount(for: connection)
        XCTAssertEqual(leasesAfterwards, leases, "the failed start gives its lease back once")
        XCTAssertEqual(server.forwardedPorts.count, 1, "the request must be sent once")

        server.releaseForwardAnswers()
        let isClosed = try await waitUntil { server.forwardedPorts.isEmpty }
        XCTAssertTrue(isClosed, "nobody owns the late listener")

        // The answers are still in step with the requests.
        let next = try await client.startForward(on: server.host, auth: auth, forward: remote)
        XCTAssertEqual(server.forwardedPorts, [try XCTUnwrap(next.boundPort)])
        await client.stopForward(next)
        XCTAssertEqual(server.forwardedPorts, [])
        await shell.close()
        try await client.shutdown()
        try await server.stop()
    }

    func testACancelledStartEndsAtOnceAndCancelsTheListenerThatComesLate() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(server)
        let (connection, shell) = try await sharedConnection(client, to: server)
        server.holdForwardAnswers()

        let start = Task { [auth, remote] in try await client.startForward(on: server.host, auth: auth, forward: remote) }
        let isListening = try await waitUntil { !server.forwardedPorts.isEmpty }
        XCTAssertTrue(isListening)
        start.cancel()
        let result = await start.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }

        server.releaseForwardAnswers()
        let isClosed = try await waitUntil { server.forwardedPorts.isEmpty }
        XCTAssertTrue(isClosed)
        XCTAssertTrue(connection.isActive)
        await shell.close()
        try await client.shutdown()
        try await server.stop()
    }

    func testAStopWithoutAnswerGivesTheLeaseBackOnce() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(server)
        let (connection, shell) = try await sharedConnection(client, to: server)
        connection.forwardManager = SSHForwardManager(connection: connection, stopAnswerTimeout: 0.25)
        let leases = await client.leaseCount(for: connection)
        let handle = try await client.startForward(on: server.host, auth: auth, forward: remote)
        server.holdForwardAnswers()

        let started = Date()
        await client.stopForward(handle)
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
        let isActive = await client.isForwardActive(handle)
        XCTAssertFalse(isActive)
        var leasesAfterwards = await client.leaseCount(for: connection)
        XCTAssertEqual(leasesAfterwards, leases)
        XCTAssertTrue(connection.isActive)

        server.releaseForwardAnswers()
        await client.stopForward(handle)
        leasesAfterwards = await client.leaseCount(for: connection)
        XCTAssertEqual(leasesAfterwards, leases, "a second stop or the late answer must release nothing")
        let next = try await client.startForward(on: server.host, auth: auth, forward: remote)
        XCTAssertEqual(server.forwardedPorts, [try XCTUnwrap(next.boundPort)])
        await client.stopForward(next)
        await shell.close()
        try await client.shutdown()
        try await server.stop()
    }

    func testARefusedStartIsReportedAndLeavesNoListener() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(server)
        let (connection, shell) = try await sharedConnection(client, to: server)
        let leases = await client.leaseCount(for: connection)
        var taken = remote
        taken.bindPort = server.port
        do {
            _ = try await client.startForward(on: server.host, auth: auth, forward: taken)
            XCTFail("The server cannot listen on a port that is in use")
        } catch {
            XCTAssertFalse(error is SSHForwardError, "\(error)")
        }
        XCTAssertEqual(server.forwardedPorts, [])
        let leasesAfterwards = await client.leaseCount(for: connection)
        XCTAssertEqual(leasesAfterwards, leases)
        await shell.close()
        try await client.shutdown()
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

    static func start(port: Int = 0) async throws -> EchoServer {
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { $0.pipeline.addHandler(EchoHandler()) }
            .bind(host: "127.0.0.1", port: port).get()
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
