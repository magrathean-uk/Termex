// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import Crypto
import NIOCore
import NIOEmbedded
@testable import NIOSSH
import XCTest

/// Runs the client against a server that these tests drive packet by packet. The cipher is AES-CTR with a MAC over the sequence
/// number, so every message that arrives proves that both sides count the packets alike.
final class StrictKeyExchangeTests: XCTestCase {
    private static let schemes: [NIOSSHTransportProtection.Type] = [AES256CTRSHA256TransportProtection.self]

    private final class Client {
        private(set) var machine = SSHConnectionStateMachine(role: .client(.init(
            userAuthDelegate: InfinitePasswordDelegate(),
            serverAuthDelegate: AcceptAllHostKeysDelegate(),
            transportProtectionSchemes: StrictKeyExchangeTests.schemes
        )))
        private let loop = EmbeddedEventLoop()
        private let allocator = ByteBufferAllocator()

        func start() throws -> ByteBuffer {
            var output = ByteBufferAllocator().buffer(capacity: 1024)
            try self.write(self.machine.start(), into: &output)
            return output
        }

        func send(_ message: SSHMessage) throws -> ByteBuffer {
            var output = ByteBufferAllocator().buffer(capacity: 1024)
            try self.write(SSHMultiMessage(message), into: &output)
            return output
        }

        /// Processes everything in `bytes` and returns what the client answers.
        func receive(_ bytes: ByteBuffer) throws -> ByteBuffer {
            var output = ByteBufferAllocator().buffer(capacity: 1024)
            var bytes = bytes
            self.machine.bufferInboundData(&bytes)
            while let result = try self.machine.processInboundMessage(allocator: self.allocator, loop: self.loop) {
                switch result {
                case .emitMessage(let message):
                    try self.write(message, into: &output)
                case .possibleFutureMessage(let future):
                    var message: SSHMultiMessage?
                    future.whenSuccess { message = $0 }
                    self.loop.run()
                    try self.write(message, into: &output)
                default:
                    break
                }
            }
            return output
        }

        private func write(_ message: SSHMultiMessage?, into output: inout ByteBuffer) throws {
            guard let message = message else { return }
            for part in message {
                try self.machine.processOutboundMessage(part, buffer: &output, allocator: self.allocator, loop: self.loop)
            }
        }
    }

    private final class Server {
        private let strict: Bool
        private let role = SSHConnectionRole.server(.init(hostKeys: [.init(ed25519Key: .init())], userAuthDelegate: DenyAllServerAuthDelegate()))
        private var parser = SSHPacketParser(isServer: true, allocator: ByteBufferAllocator())
        private var serializer = SSHPacketSerializer()
        private var keyExchange: SSHKeyExchangeStateMachine

        init(strict: Bool) {
            self.strict = strict
            self.keyExchange = Self.makeKeyExchange(role: self.role, sessionID: nil)
        }

        private static func makeKeyExchange(role: SSHConnectionRole, sessionID: ByteBuffer?) -> SSHKeyExchangeStateMachine {
            SSHKeyExchangeStateMachine(
                allocator: ByteBufferAllocator(),
                loop: EmbeddedEventLoop(),
                role: role,
                remoteVersion: Constants.version,
                keyExchangeAlgorithms: SSHKeyExchangeStateMachine.bundledKeyExchangeImplementations,
                transportProtectionSchemes: StrictKeyExchangeTests.schemes,
                previousSessionIdentifier: sessionID
            )
        }

        func packets(_ messages: SSHMessage...) throws -> ByteBuffer {
            var output = ByteBufferAllocator().buffer(capacity: 1024)
            for message in messages {
                try self.serializer.serialize(message: message, to: &output)
            }
            return output
        }

        func receive(_ bytes: ByteBuffer) {
            var bytes = bytes
            self.parser.append(bytes: &bytes)
        }

        func next() throws -> SSHMessage? {
            try self.parser.nextPacket()
        }

        /// Prepares the next key exchange of the same connection.
        func beginKeyReExchange() throws {
            self.keyExchange = Self.makeKeyExchange(role: self.role, sessionID: try XCTUnwrap(self.keyExchange.sessionID))
        }

        func keyExchangeMessage() -> SSHMessage {
            var message = self.keyExchange.createKeyExchangeMessage()
            if !self.strict {
                message.keyExchangeAlgorithms.removeAll { $0 == SSHKeyExchangeStateMachine.strictKeyExchangeServerMarker }
            }
            self.keyExchange.send(keyExchange: message)
            return .keyExchange(message)
        }

        /// Reads the client's side of the key exchange and answers it. Returns the client's key exchange message as well.
        func answerKeyExchange() throws -> (clientMessage: SSHMessage.KeyExchangeMessage, answer: ByteBuffer) {
            guard case .some(.keyExchange(let clientMessage)) = try self.next(),
                  try self.keyExchange.handle(keyExchange: clientMessage) == nil,
                  case .some(.keyExchangeInit(let clientKey)) = try self.next(),
                  case .some(.keyExchangeReply(let reply)) = try self.keyExchange.handle(keyExchangeInit: clientKey.publicKey)?.first
            else {
                throw TestError.unexpectedMessage
            }

            try self.keyExchange.send(keyExchangeReply: reply)
            let answer = try self.packets(.keyExchangeReply(reply), .newKeys)
            self.serializer.addEncryption(self.keyExchange.sendNewKeys())
            if self.strict {
                self.serializer.resetSequenceNumber()
            }
            return (clientMessage, answer)
        }

        func receiveNewKeys() throws {
            guard case .some(.newKeys) = try self.next() else {
                throw TestError.unexpectedMessage
            }
            self.parser.addEncryption(try self.keyExchange.handleNewKeys())
            if self.strict {
                self.parser.resetSequenceNumber()
            }
        }
    }

    private enum TestError: Error {
        case unexpectedMessage
    }

    private let ignore = SSHMessage.ignore(.init(data: ByteBuffer(string: "nothing")))
    private let debug = SSHMessage.debug(.init(alwaysDisplay: false, message: "nothing", language: ""))

    /// Runs the first key exchange and the login. The server sends `extraMessage` right after its key exchange message.
    private func logIn(client: Client, server: Server, extraMessage: SSHMessage? = nil) throws -> SSHMessage.KeyExchangeMessage {
        server.receive(try client.start())
        XCTAssertEqual(try server.next(), .version(Constants.version))

        server.receive(try client.receive(server.packets(.version(Constants.version), server.keyExchangeMessage())))
        if let extraMessage = extraMessage {
            server.receive(try client.receive(server.packets(extraMessage)))
        }

        let (clientMessage, answer) = try server.answerKeyExchange()
        server.receive(try client.receive(answer))
        try server.receiveNewKeys()

        // From here on each message is encrypted, so these only arrive with the right sequence numbers.
        XCTAssertEqual(try server.next(), .serviceRequest(.init(service: "ssh-userauth")))
        server.receive(try client.receive(server.packets(.serviceAccept(.init(service: "ssh-userauth")))))
        guard case .some(.userAuthRequest) = try server.next() else {
            throw TestError.unexpectedMessage
        }
        _ = try client.receive(server.packets(.userAuthSuccess))
        XCTAssertTrue(client.machine.isActive)
        return clientMessage
    }

    private func assertRunsLoginAndKeyReExchange(strict: Bool, extraMessage: SSHMessage? = nil) throws {
        let client = Client()
        let server = Server(strict: strict)

        let firstMessage = try self.logIn(client: client, server: server, extraMessage: extraMessage)
        XCTAssertEqual(firstMessage.keyExchangeAlgorithms.last, SSHKeyExchangeStateMachine.strictKeyExchangeClientMarker)

        // The server asks for new keys. An empty message is fine now, in both modes.
        try server.beginKeyReExchange()
        server.receive(try client.receive(server.packets(server.keyExchangeMessage(), self.ignore)))
        let (laterMessage, answer) = try server.answerKeyExchange()
        XCTAssertFalse(laterMessage.keyExchangeAlgorithms.contains(SSHKeyExchangeStateMachine.strictKeyExchangeClientMarker))
        server.receive(try client.receive(answer))
        try server.receiveNewKeys()
        XCTAssertTrue(client.machine.isActive)

        // Both directions work with the new keys.
        server.receive(try client.send(self.debug))
        XCTAssertEqual(try server.next(), self.debug)
        XCTAssertNoThrow(try client.receive(server.packets(self.ignore, self.ignore)))
    }

    func testStrictKeyExchangeRestartsTheSequenceNumbersEveryTime() throws {
        try self.assertRunsLoginAndKeyReExchange(strict: true)
    }

    func testServerWithoutTheMarkerSeesNoDifference() throws {
        try self.assertRunsLoginAndKeyReExchange(strict: false)
        try self.assertRunsLoginAndKeyReExchange(strict: false, extraMessage: self.ignore)
        try self.assertRunsLoginAndKeyReExchange(strict: false, extraMessage: self.debug)
    }

    func testStrictKeyExchangeRefusesEmptyMessages() throws {
        for message in [self.ignore, self.debug] {
            XCTAssertThrowsError(try self.logIn(client: Client(), server: Server(strict: true), extraMessage: message)) { error in
                XCTAssertEqual((error as? NIOSSHError)?.type, .protocolViolation)
            }
        }
    }

    func testStrictKeyExchangeHasToBeginWithTheFirstPacket() throws {
        let client = Client()
        let server = Server(strict: true)
        _ = try client.start()
        let bytes = try server.packets(.version(Constants.version), self.ignore, server.keyExchangeMessage())
        XCTAssertThrowsError(try client.receive(bytes)) { error in
            let failure = (error as? KeyExchangeFailure)?.underlying as? NIOSSHError
            XCTAssertEqual(failure?.type, .protocolViolation)
        }
    }

    func testMarkerInALaterKeyExchangeMeansNothing() throws {
        let roles: [SSHConnectionRole] = [
            .client(.init(userAuthDelegate: ExplodingAuthDelegate(), serverAuthDelegate: AcceptAllHostKeysDelegate())),
            .server(.init(hostKeys: [.init(ed25519Key: .init())], userAuthDelegate: DenyAllServerAuthDelegate())),
        ]
        for role in roles {
            for sessionID in [nil, ByteBuffer(string: "session")] {
                let machine = SSHKeyExchangeStateMachine(
                    allocator: ByteBufferAllocator(),
                    loop: EmbeddedEventLoop(),
                    role: role,
                    remoteVersion: Constants.version,
                    keyExchangeAlgorithms: SSHKeyExchangeStateMachine.bundledKeyExchangeImplementations,
                    transportProtectionSchemes: Self.schemes,
                    previousSessionIdentifier: sessionID
                )
                var message = machine.createKeyExchangeMessage()

                // Our own marker, sent back to us, isn't the one of the peer.
                XCTAssertFalse(machine.peerAnnouncesStrictKeyExchange(in: message))
                message.keyExchangeAlgorithms = [
                    SSHKeyExchangeStateMachine.strictKeyExchangeClientMarker, SSHKeyExchangeStateMachine.strictKeyExchangeServerMarker,
                ]
                XCTAssertEqual(machine.peerAnnouncesStrictKeyExchange(in: message), sessionID == nil)
            }
        }
    }
}
