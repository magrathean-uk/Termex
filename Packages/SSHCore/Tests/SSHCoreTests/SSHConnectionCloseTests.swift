import Foundation
import NIOCore
import NIOEmbedded
@testable import SSHCore
import XCTest

/// Closing must not wait for a peer that no longer answers, and a closed
/// connection must not stay in memory.
final class SSHConnectionCloseTests: XCTestCase {
    private let host = SSHHost(hostname: "close.example", port: 22, username: "u")

    func testClosedConnectionIsReleased() async throws {
        let channel = try await connectedChannel()
        var connection: SSHConnection? = SSHConnection(host: host, group: channel.eventLoop)
        connection?.channel = channel
        weak var released = connection

        await connection?.close()
        connection = nil

        XCTAssertNil(released, "a closed connection keeps its agent provider alive")
    }

    func testCloseBehindAJumpHostDoesNotWaitForTheJumpHost() async throws {
        let jumpChannel = try await connectedChannel()
        let jump = SSHConnection(host: host, group: jumpChannel.eventLoop)
        jump.channel = jumpChannel
        let peer = SilentPeer()
        let channel = try await connectedChannel(behind: peer)
        let connection = SSHConnection(host: host, group: channel.eventLoop, parent: jump)
        connection.channel = channel

        let done = Flag()
        Task {
            await connection.close()
            done.set()
        }

        let returned = try await eventually { done.isSet }
        XCTAssertTrue(returned, "the close must not wait for an answer from the jump host")
        XCTAssertFalse(jump.isActive)
        XCTAssertFalse(jumpChannel.isActive, "the jump connection must close too")
        try await answer(peer, on: channel)
    }

    func testShellCloseReleasesTheLeaseWithoutAnAnswerFromTheServer() async throws {
        let transport = try await connectedChannel()
        let made = SSHConnection(host: host, group: transport.eventLoop)
        made.channel = transport
        let client = SSHClient()
        let key = ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { made }
        let peer = SilentPeer()
        let channel = try await connectedChannel(behind: peer)
        let shell = SSHShellSession(channel: channel, output: ShellOutputQueue())
        await client.registerShell(shell, on: connection, key: key)

        let done = Flag()
        Task {
            await shell.close()
            done.set()
        }

        let returned = try await eventually { done.isSet }
        XCTAssertTrue(returned, "the close must not wait for the server")
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 0)
        let tracked = await client.isTracked(connection, for: key)
        XCTAssertFalse(tracked, "a new connect must not get the old connection")
        try await answer(peer, on: channel)
        try await client.shutdown()
    }

    func testOneConnectionThatDoesNotCloseDoesNotKeepTheOthersOpen() async throws {
        let client = SSHClient()
        let peer = SilentPeer()
        let stuck = try await connectedChannel(behind: peer)
        var others: [NIOAsyncTestingChannel] = []
        for _ in 0..<8 {
            others.append(try await connectedChannel())
        }
        for (index, channel) in ([stuck] + others).enumerated() {
            let host = SSHHost(hostname: "close.example", port: 1000 + index, username: "u")
            let key = ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
            _ = try await client.pooledConnection(for: key, keepAliveInterval: nil) {
                let connection = SSHConnection(host: host, group: channel.eventLoop)
                connection.channel = channel
                return connection
            }
        }

        let done = Flag()
        Task {
            await client.setNetworkConnectionsAllowed(false)
            done.set()
        }

        let closed = try await eventually { others.allSatisfy { !$0.isActive } }
        XCTAssertTrue(closed, "Demo Mode promises that no connection stays open")
        XCTAssertFalse(done.isSet)
        try await answer(peer, on: stuck)
        let returned = try await eventually { done.isSet }
        XCTAssertTrue(returned)
        try await client.shutdown()
    }

    private func connectedChannel(behind peer: SilentPeer? = nil) async throws -> NIOAsyncTestingChannel {
        let channel = NIOAsyncTestingChannel()
        if let peer {
            try await channel.pipeline.addHandler(peer)
        }
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        return channel
    }

    private func answer(_ peer: SilentPeer, on channel: NIOAsyncTestingChannel) async throws {
        try await channel.testingEventLoop.executeInContext { peer.answer() }
        _ = try? await channel.finish(acceptAlreadyClosed: true)
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}

/// Holds every close until `answer()`, as a server does that is out of reach.
private final class SilentPeer: ChannelOutboundHandler, @unchecked Sendable {
    typealias OutboundIn = Any
    private var context: ChannelHandlerContext?
    private var held: [EventLoopPromise<Void>] = []
    private var answers = false

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
        guard !answers else {
            context.close(mode: mode, promise: promise)
            return
        }
        if let promise { held.append(promise) }
    }

    func answer() {
        answers = true
        let promises = held
        held = []
        context?.close(mode: .all, promise: nil)
        promises.forEach { $0.succeed(()) }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
