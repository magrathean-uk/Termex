import Foundation
import NIOCore
@testable import SSHCore
import XCTest

final class SFTPProtocolTests: XCTestCase {
    func testInitPacketEncodes() {
        let packet = SFTPPacket.initialize(version: 3)
        var buffer = ByteBufferAllocator().buffer(capacity: 16)

        packet.encode(into: &buffer)

        XCTAssertEqual(buffer.readableBytes, 9)
        XCTAssertEqual(buffer.getInteger(at: 0, as: UInt32.self), 5)
        XCTAssertEqual(buffer.getInteger(at: 4, as: UInt8.self), SFTPPacketType.initialize.rawValue)
        XCTAssertEqual(buffer.getInteger(at: 5, as: UInt32.self), 3)
    }

    /// Every request byte for byte: a swapped offset and length, or a swapped
    /// old and new path, would change files on the server.
    func testRequestsEncodeToTheirExactBytes() {
        let handle = Data([0xA1, 0xB2])
        let allAttributes = SFTPFileAttributes(
            size: 0x1112_1314_1516_1718,
            uid: 0x2122_2324,
            gid: 0x3132_3334,
            permissions: 0o644,
            atime: 0x4142_4344,
            mtime: 0x5152_5354
        )
        let requests: [(packet: SFTPPacket, bytes: String)] = [
            (.initialize(version: 3),
             "000000050100000003"),
            (.open(requestID: 1, path: "/a", flags: [.write, .create, .truncate], attrs: .empty),
             "000000130300000001000000022f610000001a00000000"),
            (.open(requestID: 2, path: "/a", flags: [.read, .append, .exclusive], attrs: .init(permissions: 0o600)),
             "000000170300000002000000022f61000000250000000400000180"),
            (.close(requestID: 3, handle: handle),
             "0000000b040000000300000002a1b2"),
            (.read(requestID: 4, handle: handle, offset: 0x0102_0304_0506_0708, length: 0x090A_0B0C),
             "00000017050000000400000002a1b20102030405060708090a0b0c"),
            (.write(requestID: 5, handle: handle, offset: 0x0102_0304_0506_0708, data: Data([0xDE, 0xAD, 0xBE])),
             "0000001a060000000500000002a1b2010203040506070800000003deadbe"),
            (.lstat(requestID: 6, path: "/l"),
             "0000000b0700000006000000022f6c"),
            (.fstat(requestID: 7, handle: handle),
             "0000000b080000000700000002a1b2"),
            (.setstat(requestID: 8, path: "/s", attrs: allAttributes),
             "0000002b0900000008000000022f730000000f11121314151617182122232431323334000001a44142434451525354"),
            (.opendir(requestID: 9, path: "/d"),
             "0000000b0b00000009000000022f64"),
            (.readdir(requestID: 10, handle: handle),
             "0000000b0c0000000a00000002a1b2"),
            (.remove(requestID: 11, path: "/r"),
             "0000000b0d0000000b000000022f72"),
            (.mkdir(requestID: 12, path: "/m", attrs: .init(permissions: 0o755)),
             "000000130e0000000c000000022f6d00000004000001ed"),
            (.rmdir(requestID: 13, path: "/x"),
             "0000000b0f0000000d000000022f78"),
            (.realpath(requestID: 14, path: "."),
             "0000000a100000000e000000012e"),
            (.stat(requestID: 15, path: "/t"),
             "0000000b110000000f000000022f74"),
            (.rename(requestID: 16, oldPath: "/old", newPath: "/new"),
             "000000151200000010000000042f6f6c64000000042f6e6577"),
            (.extended(requestID: 17, name: "x@y", payload: Data([1, 2])),
             "0000000ec800000011000000037840790102")
        ]

        for (packet, bytes) in requests {
            XCTAssertEqual(encoded(packet), bytes, "\(packet)")
        }
    }

    func testOpenPacketEncodesPathFlagsAndAttributes() throws {
        let packet = SFTPPacket.open(
            requestID: 42,
            path: "/tmp/foo",
            flags: [.write, .create, .truncate],
            attrs: .init(permissions: 0o640)
        )
        var buffer = ByteBufferAllocator().buffer(capacity: 64)

        packet.encode(into: &buffer)

        XCTAssertEqual(buffer.readInteger(as: UInt32.self), UInt32(buffer.readableBytes))
        XCTAssertEqual(buffer.readInteger(as: UInt8.self), SFTPPacketType.open.rawValue)
        XCTAssertEqual(buffer.readInteger(as: UInt32.self), 42)
        XCTAssertEqual(try SFTPPacket.readString(from: &buffer), "/tmp/foo")
        XCTAssertEqual(buffer.readInteger(as: UInt32.self), 0x02 | 0x08 | 0x10)
        XCTAssertEqual(try SFTPFileAttributes.decode(from: &buffer), .init(permissions: 0o640))
        XCTAssertEqual(buffer.readableBytes, 0)
    }

    func testDirectoryPacketsEncodeRequestIDAndPath() throws {
        let packets: [(SFTPPacket, SFTPPacketType, UInt32, String)] = [
            (.opendir(requestID: 7, path: "/srv/app"), .opendir, 7, "/srv/app"),
            (.mkdir(requestID: 8, path: "/srv/app/logs", attrs: .empty), .mkdir, 8, "/srv/app/logs"),
            (.rmdir(requestID: 9, path: "/srv/app/old"), .rmdir, 9, "/srv/app/old")
        ]

        for (packet, type, id, path) in packets {
            var buffer = ByteBufferAllocator().buffer(capacity: 64)

            packet.encode(into: &buffer)

            buffer.moveReaderIndex(forwardBy: 4)
            XCTAssertEqual(buffer.readInteger(as: UInt8.self), type.rawValue)
            XCTAssertEqual(buffer.readInteger(as: UInt32.self), id)
            XCTAssertEqual(try SFTPPacket.readString(from: &buffer), path)
        }
    }

    private func encoded(_ packet: SFTPPacket) -> String {
        var buffer = ByteBufferAllocator().buffer(capacity: 64)
        packet.encode(into: &buffer)
        return buffer.readableBytesView.map { String(format: "%02x", $0) }.joined()
    }

    func testStatusPacketDecodes() throws {
        var buffer = ByteBufferAllocator().buffer(capacity: 64)
        buffer.writeInteger(UInt8(101))
        buffer.writeInteger(UInt32(7))
        buffer.writeInteger(UInt32(2))
        buffer.writeInteger(UInt32(1))
        buffer.writeString("x")
        buffer.writeInteger(UInt32(0))

        let packet = try SFTPPacket.decode(typeAndPayload: &buffer)

        guard case .status(let id, let code, let message, let language) = packet else {
            return XCTFail("Expected STATUS")
        }
        XCTAssertEqual(id, 7)
        XCTAssertEqual(code, .noSuchFile)
        XCTAssertEqual(message, "x")
        XCTAssertEqual(language, "")
    }

    func testAttributesDecodeSizeAndPermissions() throws {
        var buffer = ByteBufferAllocator().buffer(capacity: 64)
        buffer.writeInteger(UInt32(0x00000001 | 0x00000004))
        buffer.writeInteger(UInt64(12_345))
        buffer.writeInteger(UInt32(0o100644))

        let attrs = try SFTPFileAttributes.decode(from: &buffer)

        XCTAssertEqual(attrs.size, 12_345)
        XCTAssertEqual(attrs.permissions, 0o100644)
    }
}
