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

    func testOpenPacketEncodes() {
        let packet = SFTPPacket.open(
            requestID: 42,
            path: "/tmp/foo",
            flags: [.write, .create, .truncate],
            attrs: .empty
        )
        var buffer = ByteBufferAllocator().buffer(capacity: 64)

        packet.encode(into: &buffer)

        XCTAssertGreaterThan(buffer.readableBytes, 0)
        XCTAssertEqual(buffer.getInteger(at: 4, as: UInt8.self), SFTPPacketType.open.rawValue)
        XCTAssertEqual(buffer.getInteger(at: 5, as: UInt32.self), 42)
    }

    func testDirectoryPacketsEncodeRequestIDAndPath() {
        let packets: [(SFTPPacket, SFTPPacketType)] = [
            (.opendir(requestID: 7, path: "/srv/app"), .opendir),
            (.mkdir(requestID: 8, path: "/srv/app/logs", attrs: .empty), .mkdir),
            (.rmdir(requestID: 9, path: "/srv/app/old"), .rmdir)
        ]

        for (packet, type) in packets {
            var buffer = ByteBufferAllocator().buffer(capacity: 64)

            packet.encode(into: &buffer)

            XCTAssertEqual(buffer.getInteger(at: 4, as: UInt8.self), type.rawValue)
            XCTAssertEqual(buffer.getInteger(at: 5, as: UInt32.self), {
                switch type {
                case .opendir: return 7
                case .mkdir: return 8
                case .rmdir: return 9
                default: return 0
                }
            }())
        }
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
