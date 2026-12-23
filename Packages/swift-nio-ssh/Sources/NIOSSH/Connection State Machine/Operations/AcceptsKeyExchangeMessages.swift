//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2020 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
// Modified by MAGRATHEAN UK LTD for Termex, 2026: supports strict key exchange.

import NIOCore

protocol AcceptsKeyExchangeMessages {
    var keyExchangeStateMachine: SSHKeyExchangeStateMachine { get set }

    var parser: SSHPacketParser { get set }

    var connectionAttributes: SSHConnectionStateMachine.Attributes { get }
}

extension AcceptsKeyExchangeMessages {
    mutating func receiveKeyExchangeMessage(_ message: SSHMessage.KeyExchangeMessage) throws -> SSHConnectionStateMachine.StateMachineInboundProcessResult {
        let result: SSHMultiMessage?
        do {
            try self.beginStrictKeyExchangeIfAnnounced(message)
            result = try self.keyExchangeStateMachine.handle(keyExchange: message)
        }
        catch { throw KeyExchangeFailure(underlying: error) }

        if let message = result {
            return .emitMessage(message)
        } else {
            return .noMessage
        }
    }

    mutating func receiveKeyExchangeInitMessage(_ message: SSHMessage.KeyExchangeECDHInitMessage) throws -> SSHConnectionStateMachine.StateMachineInboundProcessResult {
        let result: SSHMultiMessage?
        do { result = try self.keyExchangeStateMachine.handle(keyExchangeInit: message.publicKey) }
        catch { throw KeyExchangeFailure(underlying: error) }

        if let message = result {
            return .emitMessage(message)
        } else {
            return .noMessage
        }
    }

    mutating func receiveKeyExchangeReplyMessage(_ message: SSHMessage.KeyExchangeECDHReplyMessage) throws -> SSHConnectionStateMachine.StateMachineInboundProcessResult {
        let result: EventLoopFuture<SSHMultiMessage?>
        do { result = try self.keyExchangeStateMachine.handle(keyExchangeReply: message) }
        catch { throw KeyExchangeFailure(underlying: error) }
        return .possibleFutureMessage(result)
    }

    mutating func receiveNewKeysMessage() throws {
        // Received a new keys message. Apply the encryption keys to the parser.
        let result = try self.keyExchangeStateMachine.handleNewKeys()
        self.parser.addEncryption(result)
        if self.connectionAttributes.usesStrictKeyExchange {
            self.parser.resetSequenceNumber()
        }
    }

    /// We always announce strict key exchange, so the peer's marker in its first key exchange message settles it.
    private func beginStrictKeyExchangeIfAnnounced(_ message: SSHMessage.KeyExchangeMessage) throws {
        guard self.keyExchangeStateMachine.peerAnnouncesStrictKeyExchange(in: message) else { return }

        // The parser has counted this message already. Anything before it was put there by somebody else.
        guard self.parser.sequenceNumber == 1 else {
            throw NIOSSHError.protocolViolation(protocolName: "key exchange", violation: "The key exchange message was not the first packet")
        }
        self.connectionAttributes.usesStrictKeyExchange = true
    }

    /// Messages that carry nothing are allowed at any time, except during the first strict key exchange, where they could hide
    /// that packets were removed.
    func receiveEmptyMessageDuringFirstKeyExchange() throws {
        guard !self.connectionAttributes.usesStrictKeyExchange else {
            throw NIOSSHError.protocolViolation(protocolName: "key exchange", violation: "Unexpected message during a strict key exchange")
        }
    }
}
