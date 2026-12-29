import Foundation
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

    func testOversizedLengthThrowsBeforeTheFrameIsBuffered() throws {
        // Claims a 1 GiB frame but supplies one byte.
        var b = buffer([0x40, 0x00, 0x00, 0x00, 0xFF])
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b)) { error in
            XCTAssertEqual(error as? SFTPError, .oversizedPacket(length: 0x4000_0000))
        }
        // The OpenSSH client accepts frames of up to 256 KiB, so servers may send them.
        var largest = buffer([0x00, 0x04, 0x00, 0x00, 0xFF])
        XCTAssertNil(try SFTPPacket.decode(framed: &largest))
    }

    func testLoginScriptTextIsReportedAsText() throws {
        var b = buffer(Array("Welcome back\n".utf8))
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b)) { error in
            XCTAssertTrue(error.localizedDescription.contains("login script"), error.localizedDescription)
        }
    }

    func testImpossibleFileSizeCountsAsUnknown() throws {
        let largest = UInt64(Int64.max)
        let cases: [(size: UInt64, expected: UInt64?)] = [(largest, largest), (largest + 1, nil), (UInt64.max, nil)]
        for (size, expected) in cases {
            var b = ByteBufferAllocator().buffer(capacity: 32)
            b.writeInteger(UInt8(105))
            b.writeInteger(UInt32(7))
            b.writeInteger(UInt32(0x5)) // size and permissions
            b.writeInteger(size)
            b.writeInteger(UInt32(0o100644))
            guard case .attrs(_, let attrs) = try SFTPPacket.decode(typeAndPayload: &b) else {
                return XCTFail("Expected ATTRS")
            }
            XCTAssertEqual(attrs.size, expected)
            XCTAssertEqual(attrs.permissions, 0o100644)
        }
    }

    func testUnknownStatusCodeFailsOnlyTheRequest() throws {
        var b = ByteBufferAllocator().buffer(capacity: 64)
        b.writeInteger(UInt8(101))
        b.writeInteger(UInt32(7))
        b.writeInteger(UInt32(11))
        SFTPPacket.writeString("File exists", into: &b)
        SFTPPacket.writeString("", into: &b)
        guard case .status(let id, let code, let message, _) = try SFTPPacket.decode(typeAndPayload: &b) else {
            return XCTFail("Expected STATUS")
        }
        XCTAssertEqual(id, 7)
        XCTAssertEqual(code, .failure)
        XCTAssertTrue(message.contains("File exists") && message.contains("11"), message)
    }

    func testStatusThatEndsAfterTheCodeDecodes() throws {
        var b = buffer([101, 0, 0, 0, 7, 0, 0, 0, 2])
        guard case .status(let id, let code, let message, let language) = try SFTPPacket.decode(typeAndPayload: &b) else {
            return XCTFail("Expected STATUS")
        }
        XCTAssertEqual(id, 7)
        XCTAssertEqual(code, .noSuchFile)
        XCTAssertEqual(message, "")
        XCTAssertEqual(language, "")
    }

    func testNameWithInvalidUTF8KeepsItsNeighboursAndItsBytes() throws {
        let latin1: [UInt8] = [0x63, 0x61, 0x66, 0xE9, 0x2E, 0x74, 0x78, 0x74] // "café.txt"
        var b = ByteBufferAllocator().buffer(capacity: 128)
        b.writeInteger(UInt8(104))
        b.writeInteger(UInt32(1))
        b.writeInteger(UInt32(3))
        for name in [Array("a.txt".utf8), latin1, Array("ű.txt".utf8)] {
            SFTPPacket.writeBinaryString(Data(name), into: &b)
            SFTPPacket.writeBinaryString(Data(name), into: &b) // longname
            SFTPFileAttributes.encode(.empty, into: &b)
        }
        guard case .name(_, let items) = try SFTPPacket.decode(typeAndPayload: &b) else {
            return XCTFail("Expected NAME")
        }
        XCTAssertEqual(items.map(\.filename), ["a.txt", "caf\u{FFFD}E9.txt", "ű.txt"])

        // A request that uses the name sends the server's own bytes back.
        var request = ByteBufferAllocator().buffer(capacity: 64)
        SFTPPacket.stat(requestID: 1, path: "/d/\(items[1].filename)").encode(into: &request)
        let sent = request.readBytes(length: request.readableBytes) ?? []
        XCTAssertEqual(Array(sent.suffix(3 + latin1.count)), Array("/d/".utf8) + latin1)
    }

    func testRawNamesSurviveTheRoundTrip() {
        let names: [[UInt8]] = [
            [0xFF],
            [0xC0, 0xAF], // an overlong slash must not become a slash
            [0xED, 0xA0, 0x80], // a surrogate
            [0xE2, 0x82], // a cut-off sequence
            [0xF0, 0x9F, 0x98, 0x80, 0x80], // an emoji and a stray byte
            Array("\u{FFFD}E9".utf8), // valid, but looks like a written-out byte
            Array("\u{FFFD}2F \u{FFFD}e9 \u{FFFD}".utf8),
        ]
        for name in names {
            let string = SFTPRawName.string(from: Data(name))
            XCTAssertEqual([UInt8](SFTPRawName.bytes(from: string)), name, string)
            XCTAssertTrue(SFTPClient.isSafeEntryName(string), string)
        }
        XCTAssertEqual(SFTPRawName.string(from: Data("árvíz\u{301} 😀".utf8)), "árvíz\u{301} 😀")
        XCTAssertNotEqual(SFTPRawName.string(from: Data([0xE9])), SFTPRawName.string(from: Data("\u{FFFD}E9".utf8)))
    }

    func testExtendedAttributesDoNotShiftTheNextName() throws {
        var b = ByteBufferAllocator().buffer(capacity: 128)
        b.writeInteger(UInt8(104))
        b.writeInteger(UInt32(1))
        b.writeInteger(UInt32(2))
        SFTPPacket.writeString("first", into: &b)
        SFTPPacket.writeString("first", into: &b)
        b.writeInteger(UInt32(0x8000_0004)) // permissions and extended
        b.writeInteger(UInt32(0o100644))
        b.writeInteger(UInt32(1))
        SFTPPacket.writeString("vendor@example.com", into: &b)
        SFTPPacket.writeString("value", into: &b)
        SFTPPacket.writeString("second", into: &b)
        SFTPPacket.writeString("second", into: &b)
        SFTPFileAttributes.encode(.empty, into: &b)
        guard case .name(_, let items) = try SFTPPacket.decode(typeAndPayload: &b) else {
            return XCTFail("Expected NAME")
        }
        XCTAssertEqual(items.map(\.filename), ["first", "second"])
        XCTAssertEqual(items.first?.attrs.permissions, 0o100644)
    }

    func testUnknownPacketTypeThrows() throws {
        var b = buffer([0x00, 0x00, 0x00, 0x01, 254])
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b)) {
            XCTAssertEqual($0 as? SFTPError, .invalidPacket)
        }
    }

    func testKnownRequestTypeIsNotAReply() throws {
        var b = buffer([0x00, 0x00, 0x00, 0x01, SFTPPacketType.extended.rawValue])
        XCTAssertThrowsError(try SFTPPacket.decode(framed: &b)) {
            XCTAssertEqual($0 as? SFTPError, .unexpectedPacket)
        }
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
