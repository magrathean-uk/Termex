import NIOCore
@testable import SSHCore
import XCTest

/// Adversarial-input coverage for the SFTP framed decoder — the wire-facing
/// parser of untrusted server data. Verifies it rejects malformed frames
/// cleanly and never over-allocates from attacker-controlled counts/lengths.
final class SFTPDecoderHardeningTests: XCTestCase {
    private func buffer(_ bytes: [UInt8]) -> ByteBuffer {
        var b = ByteBufferAllocator().buffer(capacity: bytes.count)
        b.writeBytes(bytes)
        return b
    }

    func testEmptyBufferNeedsMoreData() throws {
        var b = ByteBufferAllocator().buffer(capacity: 0)
        XCTAssertNil(try SFTPPacket.decode(framed: &b))
    }

    func testPartialLengthPrefixNeedsMoreData() throws {
        var b = buffer([0x00, 0x00]) // fewer than 4 length bytes
        XCTAssertNil(try SFTPPacket.decode(framed: &b))
    }

    func testZeroLengthFrameThrows() throws {
        var b = buffer([0x00, 0x00, 0x00, 0x00]) // frameLength == 0
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b))
    }

    func testOversizedLengthWaitsRatherThanAllocating() throws {
        // Claims a 1 GiB frame but supplies one byte: must return needMoreData
        // (nil), never pre-allocate from the length prefix.
        var b = buffer([0x40, 0x00, 0x00, 0x00, 0xFF])
        XCTAssertNil(try SFTPPacket.decode(framed: &b))
        XCTAssertEqual(b.readableBytes, 5) // nothing consumed
    }

    func testUnknownPacketTypeThrows() throws {
        // frameLength = 1, payload = single unknown type byte (200).
        var b = buffer([0x00, 0x00, 0x00, 0x01, 200])
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b))
    }

    func testHugeNameCountThrowsWithoutOverallocating() throws {
        // NAME (104) + requestID(4) + count(0xFFFFFFFF) and no items.
        // The decoder must NOT reserve ~4 billion entries; it should throw
        // cleanly when the (absent) items can't be read.
        var payload: [UInt8] = [104]                 // type = name
        payload += [0, 0, 0, 1]                       // requestID = 1
        payload += [0xFF, 0xFF, 0xFF, 0xFF]           // count = UInt32.max
        let frameLen = UInt32(payload.count)
        var bytes: [UInt8] = [
            UInt8((frameLen >> 24) & 0xff), UInt8((frameLen >> 16) & 0xff),
            UInt8((frameLen >> 8) & 0xff), UInt8(frameLen & 0xff),
        ]
        bytes += payload
        var b = buffer(bytes)
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b))
    }

    func testStatusWithTruncatedMessageThrows() throws {
        // STATUS (101) + requestID(4) + code(4) + string length claiming 99 bytes
        // with none present → clean throw.
        var payload: [UInt8] = [101]
        payload += [0, 0, 0, 1]                       // requestID
        payload += [0, 0, 0, 0]                       // code = ok(0)
        payload += [0, 0, 0, 99]                      // message length = 99 (absent)
        let frameLen = UInt32(payload.count)
        var bytes: [UInt8] = [
            UInt8((frameLen >> 24) & 0xff), UInt8((frameLen >> 16) & 0xff),
            UInt8((frameLen >> 8) & 0xff), UInt8(frameLen & 0xff),
        ]
        bytes += payload
        var b = buffer(bytes)
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b))
    }
}
