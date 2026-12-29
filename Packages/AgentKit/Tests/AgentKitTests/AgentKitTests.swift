import Crypto
import Foundation
import NIOCore
import NIOEmbedded
import XCTest
@testable import AgentKit

final class AgentKitTests: XCTestCase {
    func testIdentityRequestReturnsIdentityFrame() async throws {
        let provider = RecordingAgentProvider(
            identities: [
                AgentIdentity(publicKey: Data([1, 2, 3]), comment: "work key")
            ],
            signature: Data([9, 9])
        )
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])

        var request = AgentWireWriter()
        request.writeByte(AgentMessageType.requestIdentities.rawValue)
        try await channel.writeInbound(frame(request.data, allocator: channel.allocator))

        let response = try await outboundPayload(from: channel)
        var reader = AgentWireReader(response)
        XCTAssertEqual(reader.readByte(), AgentMessageType.identitiesAnswer.rawValue)
        XCTAssertEqual(reader.readUInt32(), 1)
        XCTAssertEqual(reader.readString(), Data([1, 2, 3]))
        XCTAssertEqual(reader.readString().flatMap { String(data: $0, encoding: .utf8) }, "work key")
        _ = try await channel.finish()
    }

    func testRepliesStayInRequestOrderWhenAnEarlierRequestIsSlow() async throws {
        let provider = SlowIdentityProvider()
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])

        var slow = AgentWireWriter()
        slow.writeByte(AgentMessageType.requestIdentities.rawValue)
        var invalid = AgentWireWriter()
        invalid.writeByte(0xEE)
        try await channel.writeInbound(frame(slow.data, allocator: channel.allocator))
        try await channel.writeInbound(frame(invalid.data, allocator: channel.allocator))

        // The failure for the second request is ready at once, but must wait.
        try await Task.sleep(nanoseconds: 100_000_000)
        provider.release()

        let first = try await outboundPayload(from: channel)
        let second = try await outboundPayload(from: channel)
        XCTAssertEqual(first.first, AgentMessageType.identitiesAnswer.rawValue)
        XCTAssertEqual(second.first, AgentMessageType.failure.rawValue)
        _ = try await channel.finish()
    }

    func testSignRequestDelegatesToProviderAndReturnsSignature() async throws {
        let provider = RecordingAgentProvider(identities: [], signature: Data([7, 8, 9]))
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])

        var request = AgentWireWriter()
        request.writeByte(AgentMessageType.signRequest.rawValue)
        request.writeString(Data([4, 5, 6]))
        request.writeString(Data("payload".utf8))
        request.writeUInt32(AgentSignatureFlags.rsaSha2_512)
        try await channel.writeInbound(frame(request.data, allocator: channel.allocator))

        let response = try await outboundPayload(from: channel)
        var reader = AgentWireReader(response)
        XCTAssertEqual(reader.readByte(), AgentMessageType.signResponse.rawValue)
        XCTAssertEqual(reader.readString(), Data([7, 8, 9]))
        XCTAssertEqual(provider.lastSignedKey, Data([4, 5, 6]))
        XCTAssertEqual(provider.lastSignedData, Data("payload".utf8))
        XCTAssertEqual(provider.lastFlags, AgentSignatureFlags.rsaSha2_512)
        _ = try await channel.finish()
    }

    func testRequestsBeyondTheLimitWaitUntilEarlierOnesAreAnswered() async throws {
        let provider = GatedSigningProvider()
        defer { provider.open() }
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])
        let limit = AgentServerHandler.maximumPendingRequests
        let requests = (0..<(limit * 2 + 1)).map { Data([UInt8($0)]) }

        var burst = channel.allocator.buffer(capacity: 0)
        for request in requests {
            burst.writeImmutableBuffer(frame(signRequest(data: request), allocator: channel.allocator))
        }
        try await channel.writeInbound(burst)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while provider.startedCount < limit, clock.now < deadline {
            try await clock.sleep(for: .milliseconds(5))
        }
        let startedWhileHeld = provider.open()
        XCTAssertEqual(startedWhileHeld, limit, "Only the first request window may start before the gate opens")

        for request in requests {
            var response = AgentWireReader(try await outboundPayload(from: channel))
            XCTAssertEqual(response.readByte(), AgentMessageType.signResponse.rawValue)
            XCTAssertEqual(response.readString(), request)
        }
        XCTAssertEqual(provider.startedCount, requests.count)
        _ = try await channel.finish()
    }

    func testClosingTheChannelCancelsWaitingSignatures() async throws {
        let provider = GatedSigningProvider()
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])
        try await channel.writeInbound(frame(signRequest(), allocator: channel.allocator))
        for _ in 0..<200 where provider.startedCount == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(provider.startedCount, 1)

        try await channel.close()
        for _ in 0..<200 where provider.cancelledCount == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(provider.cancelledCount, 1)
        provider.open()
    }

    func testInvalidMessageReturnsFailureFrame() async throws {
        let provider = RecordingAgentProvider(identities: [], signature: Data())
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])

        try await channel.writeInbound(frame(Data([255]), allocator: channel.allocator))

        let response = try await outboundPayload(from: channel)
        var reader = AgentWireReader(response)
        XCTAssertEqual(reader.readByte(), AgentMessageType.failure.rawValue)
        _ = try await channel.finish()
    }

    func testOversizedFrameReturnsFailureWithoutBufferingPayload() async throws {
        let provider = RecordingAgentProvider(identities: [], signature: Data())
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])

        var header = channel.allocator.buffer(capacity: 4)
        header.writeInteger(UInt32.max)
        try await channel.writeInbound(header)

        var reader = AgentWireReader(try await outboundPayload(from: channel))
        XCTAssertEqual(reader.readByte(), AgentMessageType.failure.rawValue)
        _ = try? await channel.finish()
    }

    func testRepeatedIdentityRequestsRemainServable() async throws {
        let provider = RecordingAgentProvider(
            identities: [AgentIdentity(publicKey: Data([1]), comment: "key")],
            signature: Data()
        )
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])

        var request = AgentWireWriter()
        request.writeByte(AgentMessageType.requestIdentities.rawValue)
        for _ in 0..<32 {
            try await channel.writeInbound(frame(request.data, allocator: channel.allocator))
            var response = AgentWireReader(try await outboundPayload(from: channel))
            XCTAssertEqual(response.readByte(), AgentMessageType.identitiesAnswer.rawValue)
        }
        _ = try await channel.finish()
    }

    func testSessionBindAcceptsValidSignatureAndRejectsReplay() async throws {
        let provider = RecordingAgentProvider(identities: [], signature: Data())
        let channel = await NIOAsyncTestingChannel(handlers: [AgentServerHandler(provider: provider)])
        let hostKey = Curve25519.Signing.PrivateKey()
        let sessionId = Data("session-one".utf8)
        let payload = try sessionBindPayload(hostKey: hostKey, sessionId: sessionId, isForwarding: false)

        try await channel.writeInbound(frame(payload, allocator: channel.allocator))

        var successReader = AgentWireReader(try await outboundPayload(from: channel))
        XCTAssertEqual(successReader.readByte(), AgentMessageType.success.rawValue)

        try await channel.writeInbound(frame(payload, allocator: channel.allocator))

        var replayReader = AgentWireReader(try await outboundPayload(from: channel))
        XCTAssertEqual(replayReader.readByte(), AgentMessageType.failure.rawValue)
        _ = try await channel.finish()
    }
}

private final class RecordingAgentProvider: AgentIdentityProvider, @unchecked Sendable {
    private let lock = NSLock()
    private let identities: [AgentIdentity]
    private let signature: Data
    private var signedKey: Data?
    private var signedData: Data?
    private var signedFlags: UInt32?

    init(identities: [AgentIdentity], signature: Data) {
        self.identities = identities
        self.signature = signature
    }

    var lastSignedKey: Data? {
        lock.withLock { signedKey }
    }

    var lastSignedData: Data? {
        lock.withLock { signedData }
    }

    var lastFlags: UInt32? {
        lock.withLock { signedFlags }
    }

    func listIdentities() async throws -> [AgentIdentity] {
        identities
    }

    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data {
        lock.withLock {
            signedKey = publicKey
            signedData = data
            signedFlags = flags
        }
        return signature
    }
}

private func signRequest(data: Data = Data("payload".utf8)) -> Data {
    var request = AgentWireWriter()
    request.writeByte(AgentMessageType.signRequest.rawValue)
    request.writeString(Data([4, 5, 6]))
    request.writeString(data)
    request.writeUInt32(0)
    return request.data
}

/// Holds every signature back until it is opened or the request is cancelled.
private final class GatedSigningProvider: AgentIdentityProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var started = 0
    private var cancelled = 0

    var startedCount: Int { lock.withLock { started } }
    var cancelledCount: Int { lock.withLock { cancelled } }

    @discardableResult
    func open() -> Int {
        lock.withLock {
            isOpen = true
            return started
        }
    }

    func listIdentities() async throws -> [AgentIdentity] { [] }

    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data {
        lock.withLock { started += 1 }
        while !lock.withLock({ isOpen }) {
            do {
                try await Task.sleep(nanoseconds: 5_000_000)
            } catch {
                lock.withLock { cancelled += 1 }
                throw error
            }
        }
        return data
    }
}

private func frame(_ payload: Data, allocator: ByteBufferAllocator) -> ByteBuffer {
    var buffer = allocator.buffer(capacity: payload.count + 4)
    buffer.writeInteger(UInt32(payload.count))
    buffer.writeBytes(payload)
    return buffer
}

private func outboundPayload(from channel: NIOAsyncTestingChannel) async throws -> Data {
    var buffer = try await channel.waitForOutboundWrite(as: ByteBuffer.self)
    guard let length = buffer.readInteger(as: UInt32.self),
          let bytes = buffer.readBytes(length: Int(length)) else {
        XCTFail("Malformed agent response frame.")
        return Data()
    }
    return Data(bytes)
}

private func sessionBindPayload(
    hostKey: Curve25519.Signing.PrivateKey,
    sessionId: Data,
    isForwarding: Bool
) throws -> Data {
    var hostKeyBlob = AgentWireWriter()
    hostKeyBlob.writeString(Data("ssh-ed25519".utf8))
    hostKeyBlob.writeString(hostKey.publicKey.rawRepresentation)

    let signature = try hostKey.signature(for: sessionId)
    var signatureBlob = AgentWireWriter()
    signatureBlob.writeString(Data("ssh-ed25519".utf8))
    signatureBlob.writeString(signature)

    var request = AgentWireWriter()
    request.writeByte(AgentMessageType.extensionRequest.rawValue)
    request.writeString(Data(AgentExtension.sessionBind.rawValue.utf8))
    request.writeString(hostKeyBlob.data)
    request.writeString(sessionId)
    request.writeString(signatureBlob.data)
    request.writeBool(isForwarding)
    return request.data
}

private final class SlowIdentityProvider: AgentIdentityProvider, @unchecked Sendable {
    private let gate = AsyncStream<Void>.makeStream()

    func release() { gate.continuation.yield() }

    func listIdentities() async throws -> [AgentIdentity] {
        for await _ in gate.stream { break }
        return []
    }

    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data { Data() }
}
