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

import NIOCore

protocol AcceptsKeyExchangeMessages {
    var keyExchangeStateMachine: SSHKeyExchangeStateMachine { get set }

    var parser: SSHPacketParser { get set }
}

extension AcceptsKeyExchangeMessages {
    mutating func receiveKeyExchangeMessage(_ message: SSHMessage.KeyExchangeMessage) throws -> SSHConnectionStateMachine.StateMachineInboundProcessResult {
        let result: SSHMultiMessage?
        do { result = try self.keyExchangeStateMachine.handle(keyExchange: message) }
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
    }
}
