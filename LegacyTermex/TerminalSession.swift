import Foundation
import NIOCore
@preconcurrency import NIOSSH

/// Streaming SSH shell session with PTY and keepalive.
final class TerminalShellSession {
    private let channel: Channel
    private let outputContinuation: AsyncStream<[UInt8]>.Continuation
    private var keepAliveTask: Task<Void, Never>?
    
    let output: AsyncStream<[UInt8]>
    
    init(channel: Channel, output: AsyncStream<[UInt8]>, continuation: AsyncStream<[UInt8]>.Continuation) {
        self.channel = channel
        self.output = output
        self.outputContinuation = continuation
        // Keepalive handled by the SSH server or client configuration.
    }
    
    func send(_ command: String) async throws {
        let buffer = channel.allocator.buffer(string: command)
        let data = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
        try await channel.writeAndFlush(data)
    }
    
    func close() async {
        outputContinuation.finish()
        try? await channel.close(mode: .all)
    }

    func resize(columns: Int, rows: Int) {
        let request = SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: columns,
            terminalRowHeight: rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0
        )
        channel.eventLoop.execute {
            self.channel.triggerUserOutboundEvent(request, promise: nil)
        }
    }

}

final class TerminalInboundHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    
    private let continuation: AsyncStream<[UInt8]>.Continuation
    
    init(continuation: AsyncStream<[UInt8]>.Continuation) {
        self.continuation = continuation
    }
    
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let sshData = unwrapInboundIn(data)
        switch sshData.data {
        case .byteBuffer(var buffer):
            if let bytes = buffer.readBytes(length: buffer.readableBytes) {
                continuation.yield(bytes)
            }
        default:
            break
        }
    }
    
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        let message = "✗ \(error.localizedDescription)\n"
        continuation.yield(Array(message.utf8))
        context.close(promise: nil)
        continuation.finish()
    }
    
    func channelInactive(context: ChannelHandlerContext) {
        continuation.finish()
    }
}
