import NIOCore

public struct SFTPPacketDecoder: ByteToMessageDecoder {
    public typealias InboundOut = SFTPPacket

    public init() {}

    public mutating func decode(context: ChannelHandlerContext, buffer: inout ByteBuffer) throws -> DecodingState {
        guard let packet = try SFTPPacket.decode(framed: &buffer) else {
            return .needMoreData
        }
        context.fireChannelRead(wrapInboundOut(packet))
        return .continue
    }
}

public struct SFTPPacketEncoder: MessageToByteEncoder {
    public typealias OutboundIn = SFTPPacket

    public init() {}

    public func encode(data: SFTPPacket, out: inout ByteBuffer) throws {
        data.encode(into: &out)
    }
}
