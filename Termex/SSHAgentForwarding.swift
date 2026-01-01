import Foundation
import NIOCore
@preconcurrency import NIOSSH

final class SSHAgentForwardingHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private enum AgentMessageType {
        static let failure: UInt8 = 5
        static let requestIdentities: UInt8 = 11
        static let identitiesAnswer: UInt8 = 12
        static let signRequest: UInt8 = 13
        static let signResponse: UInt8 = 14
    }

    private let agent: SSHAgent
    private var buffer: ByteBuffer

    init(agent: SSHAgent) {
        self.agent = agent
        self.buffer = ByteBufferAllocator().buffer(capacity: 0)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let sshData = unwrapInboundIn(data)
        guard case .byteBuffer(var inbound) = sshData.data else { return }
        buffer.writeBuffer(&inbound)
        processBuffer(context: context)
    }

    private func processBuffer(context: ChannelHandlerContext) {
        while true {
            guard let length: UInt32 = buffer.getInteger(at: buffer.readerIndex) else { return }
            let totalLength = Int(length) + MemoryLayout<UInt32>.size
            guard buffer.readableBytes >= totalLength else { return }
            _ = buffer.readInteger(as: UInt32.self)
            guard var payload = buffer.readSlice(length: Int(length)) else { return }
            handleMessage(&payload, context: context)
        }
    }

    private func handleMessage(_ payload: inout ByteBuffer, context: ChannelHandlerContext) {
        guard let type: UInt8 = payload.readInteger() else { return }
        switch type {
        case AgentMessageType.requestIdentities:
            sendIdentities(context: context)
        case AgentMessageType.signRequest:
            handleSignRequest(&payload, context: context)
        default:
            sendFailure(context: context)
        }
    }

    private func sendIdentities(context: ChannelHandlerContext) {
        let identities = agent.identities()
        var payload = context.channel.allocator.buffer(capacity: 64 + identities.count * 96)
        payload.writeInteger(AgentMessageType.identitiesAnswer)
        payload.writeInteger(UInt32(identities.count))
        for key in identities {
            let keyBlob = agent.publicKeyBlob(for: key)
            writeSSHString(keyBlob, into: &payload)
            writeSSHString(key.comment.data(using: .utf8) ?? Data(), into: &payload)
        }
        sendPayload(payload, context: context)
    }

    private func handleSignRequest(_ payload: inout ByteBuffer, context: ChannelHandlerContext) {
        guard let keyBlob = readSSHString(from: &payload),
              let data = readSSHString(from: &payload),
              let _: UInt32 = payload.readInteger() else {
            sendFailure(context: context)
            return
        }

        guard let key = agent.key(for: keyBlob) else {
            sendFailure(context: context)
            return
        }

        do {
            let signature = try agent.signature(for: data, using: key)
            var response = context.channel.allocator.buffer(capacity: signature.count + 8)
            response.writeInteger(AgentMessageType.signResponse)
            writeSSHString(signature, into: &response)
            sendPayload(response, context: context)
        } catch {
            sendFailure(context: context)
        }
    }

    private func sendFailure(context: ChannelHandlerContext) {
        var payload = context.channel.allocator.buffer(capacity: 1)
        payload.writeInteger(AgentMessageType.failure)
        sendPayload(payload, context: context)
    }

    private func sendPayload(_ payload: ByteBuffer, context: ChannelHandlerContext) {
        var payload = payload
        var message = context.channel.allocator.buffer(capacity: payload.readableBytes + 4)
        message.writeInteger(UInt32(payload.readableBytes))
        message.writeBuffer(&payload)
        let data = SSHChannelData(type: .channel, data: .byteBuffer(message))
        context.writeAndFlush(wrapOutboundOut(data), promise: nil)
    }

    private func readSSHString(from buffer: inout ByteBuffer) -> Data? {
        guard let length: UInt32 = buffer.readInteger() else { return nil }
        guard let bytes = buffer.readBytes(length: Int(length)) else { return nil }
        return Data(bytes)
    }

    private func writeSSHString(_ data: Data, into buffer: inout ByteBuffer) {
        buffer.writeInteger(UInt32(data.count))
        buffer.writeBytes(data)
    }
}
