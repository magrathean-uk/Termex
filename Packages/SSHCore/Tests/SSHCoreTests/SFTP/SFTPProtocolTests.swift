import Foundation
import NIOCore
@testable import SSHCore
import XCTest

final class SFTPProtocolTests: XCTestCase {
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
}
