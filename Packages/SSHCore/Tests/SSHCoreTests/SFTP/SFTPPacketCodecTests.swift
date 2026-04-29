import NIOCore
import NIOEmbedded
@testable import SSHCore
import XCTest

final class SFTPPacketCodecTests: XCTestCase {
    func testDecoderWaitsForCompleteFrame() throws {
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(ByteToMessageHandler(SFTPPacketDecoder()))

        var buffer = ByteBufferAllocator().buffer(capacity: 16)
        buffer.writeInteger(UInt32(5))
        buffer.writeInteger(UInt8(2))
        buffer.writeInteger(UInt32(3))

        let first = buffer.readSlice(length: 6)!
        XCTAssertNoThrow(try channel.writeInbound(first))
        XCTAssertNil(try channel.readInbound(as: SFTPPacket.self))

        let second = buffer
        XCTAssertNoThrow(try channel.writeInbound(second))
        let packet = try XCTUnwrap(try channel.readInbound(as: SFTPPacket.self))
        guard case .version(let version) = packet else {
            return XCTFail("Expected VERSION")
        }
        XCTAssertEqual(version, 3)
    }
}
