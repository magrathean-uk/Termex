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
        guard case .version(let version, _) = packet else {
            return XCTFail("Expected VERSION")
        }
        XCTAssertEqual(version, 3)
    }

    func testInboundFramerDiscardsConsumedBytes() throws {
        var framer = SFTPInboundFramer()
        // VERSION packet: length 5, type 2, version 3 (9 bytes on the wire).
        func versionFrame() -> ByteBuffer {
            var frame = ByteBufferAllocator().buffer(capacity: 9)
            frame.writeInteger(UInt32(5))
            frame.writeInteger(UInt8(2))
            frame.writeInteger(UInt32(3))
            return frame
        }

        var decoded = 0
        for _ in 0..<1_000 {
            var incoming = versionFrame()
            decoded += try framer.append(&incoming).count
            XCTAssertEqual(framer.buffer.readerIndex, 0)
            XCTAssertEqual(framer.buffer.readableBytes, 0)
        }
        XCTAssertEqual(decoded, 1_000)

        // A partial frame stays buffered (and only it) until the rest arrives.
        var frame = versionFrame()
        var head = frame.readSlice(length: 6)!
        XCTAssertTrue(try framer.append(&head).isEmpty)
        XCTAssertEqual(framer.buffer.readerIndex, 0)
        XCTAssertEqual(framer.buffer.readableBytes, 6)
        let packets = try framer.append(&frame)
        XCTAssertEqual(packets.count, 1)
        XCTAssertEqual(framer.buffer.readableBytes, 0)
    }
}
