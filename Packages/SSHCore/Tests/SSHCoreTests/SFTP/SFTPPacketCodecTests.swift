import NIOCore
@testable import SSHCore
import XCTest

final class SFTPPacketCodecTests: XCTestCase {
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
