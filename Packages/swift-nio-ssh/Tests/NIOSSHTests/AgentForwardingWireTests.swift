// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import NIOCore
@testable import NIOSSH
import XCTest

final class AgentForwardingWireTests: XCTestCase {
    func testAgentRequestEncodingAndDecoding() throws {
        for wantReply in [false, true] {
            let event = SSHChannelRequestEvent.AgentForwardingRequest(wantReply: wantReply)
            let message = SSHMessage(event, recipientChannel: 42)
            var encoded = ByteBufferAllocator().buffer(capacity: 40)
            encoded.writeSSHMessage(message)

            let expectedBytes: [UInt8] = [98, 0, 0, 0, 42, 0, 0, 0, 26]
                + Array("auth-agent-req@openssh.com".utf8)
                + [wantReply ? 1 : 0]
            XCTAssertEqual(Array(encoded.readableBytesView), expectedBytes)

            var received = ByteBufferAllocator().buffer(capacity: expectedBytes.count)
            received.writeBytes(expectedBytes)
            let decoded = try XCTUnwrap(received.readSSHMessage())
            XCTAssertEqual(decoded, message)
            guard case .channelRequest(let request) = decoded else {
                return XCTFail("Expected a channel request")
            }
            let decodedEvent = try XCTUnwrap(SSHChannelRequestEvent.fromMessage(request) as? SSHChannelRequestEvent.AgentForwardingRequest)
            XCTAssertEqual(decodedEvent, event)
            XCTAssertEqual(received.readableBytes, 0)
        }
    }
}
