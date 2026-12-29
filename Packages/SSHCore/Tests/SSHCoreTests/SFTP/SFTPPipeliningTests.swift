import Crypto
import Foundation
import NIOCore
@testable import SSHCore
import XCTest

/// Covers the windowed SFTP pipeline added for throughput: downloads must keep
/// multiple READ requests in flight and reassemble out-of-order replies into
/// the file in strict offset order; uploads must keep multiple WRITEs in flight.
final class SFTPPipeliningTests: XCTestCase {
    func testPipelinedDownloadReassemblesOutOfOrderReplies() async throws {
        let writer = ManualPipelineWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("download.bin")

        // 8 bytes, 4-byte chunks, window of 4 → two reads issued concurrently.
        let expected = Data([10, 11, 12, 13, 20, 21, 22, 23])
        endWithTest(session)
        let task = Task {
            try await sftp.download(
                remotePath: "/remote/source.bin",
                localURL: destination,
                chunkSize: 4,
                inFlightWindow: 4
            )
        }

        guard case .open(let openID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected OPEN")
        }
        await session.receive(.handle(requestID: openID, handle: Data([1])))

        guard case .fstat(let fstatID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected FSTAT")
        }
        await session.receive(.attrs(requestID: fstatID, attrs: .init(size: 8)))

        // Collect both concurrent READs, then answer the SECOND one first.
        var reads: [(id: UInt32, offset: UInt64)] = []
        for _ in 0..<2 {
            guard case .read(let id, _, let offset, _) = try await writer.nextPacket() else {
                return XCTFail("Expected READ")
            }
            reads.append((id, offset))
        }
        let high = reads.first { $0.offset == 4 }!
        let low = reads.first { $0.offset == 0 }!
        await session.receive(.data(requestID: high.id, data: Data([20, 21, 22, 23])))
        await session.receive(.data(requestID: low.id, data: Data([10, 11, 12, 13])))

        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        let hash = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), expected)
        XCTAssertEqual(hash, SHA256.hash(data: expected).hexString)
    }

    /// A server that withholds one reply must not make the app hold the rest
    /// of the file in memory while it waits.
    func testDownloadStopsRequestingWhileOneReplyIsWithheld() async throws {
        let writer = ManualPipelineWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("download.bin")

        endWithTest(session)
        let task = Task {
            try await sftp.download(
                remotePath: "/remote/source.bin",
                localURL: destination,
                chunkSize: 1,
                inFlightWindow: 2
            )
        }
        guard case .open(let openID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected OPEN")
        }
        await session.receive(.handle(requestID: openID, handle: Data([1])))
        guard case .fstat(let fstatID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected FSTAT")
        }
        await session.receive(.attrs(requestID: fstatID, attrs: .init(size: 1_000)))

        // Both slots must be filled before a reply, regardless of wire order.
        var initial: [UInt64: UInt32] = [:]
        for _ in 0..<2 {
            guard case .read(let id, _, let offset, 1) = try await writer.nextPacket() else {
                return XCTFail("Expected two concurrent one-byte READs")
            }
            XCTAssertNil(initial.updateValue(id, forKey: offset))
        }
        XCTAssertEqual(initial.keys.sorted(), [0, 1])
        let ahead = try XCTUnwrap(initial[1])
        await session.receive(.data(requestID: ahead, data: Data([1])))

        // The unanswered offset zero allows only four windows of read-ahead.
        for offset in UInt64(2)..<8 {
            guard case .read(let id, _, let received, 1) = try await writer.nextPacket() else {
                return XCTFail("Expected READ at offset \(offset)")
            }
            XCTAssertEqual(received, offset)
            await session.receive(.data(requestID: id, data: Data([UInt8(offset)])))
        }
        if let extra = try await writer.nextPacketIfAny() {
            task.cancel()
            return XCTFail("Unexpected packet while the first READ is unanswered: \(extra)")
        }

        task.cancel()
        guard case .close(let closeID, let handle) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE after cancellation")
        }
        XCTAssertEqual(handle, Data([1]))
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testPipelinedUploadKeepsMultipleWritesInFlight() async throws {
        let writer = ManualPipelineWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("upload.bin")
        let payload = Data([0, 1, 2, 3, 4, 5, 6, 7])
        try payload.write(to: source)

        endWithTest(session)
        let task = Task {
            try await sftp.uploadResumable(
                localURL: source,
                remotePath: "/remote/dest.bin",
                temporaryRemotePath: "/remote/.dest.tmp",
                resumeOffset: 0,
                chunkSize: 4,
                inFlightWindow: 4
            )
        }

        guard case .open(let openID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected OPEN")
        }
        await session.receive(.handle(requestID: openID, handle: Data([2])))

        var writes: [(id: UInt32, offset: UInt64)] = []
        for _ in 0..<2 {
            guard case .write(let id, _, let offset, let data) = try await writer.nextPacket() else {
                return XCTFail("Expected WRITE")
            }
            XCTAssertEqual(data.count, 4)
            writes.append((id, offset))
        }
        XCTAssertEqual(Set(writes.map(\.offset)), [0, 4])
        // Ack out of order.
        for write in writes.reversed() {
            await session.receive(.status(requestID: write.id, code: .ok, message: "", language: ""))
        }

        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        guard case .lstat(let lstatID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected LSTAT of the target")
        }
        await session.receive(.status(requestID: lstatID, code: .noSuchFile, message: "", language: ""))

        guard case .rename(let renameID, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected RENAME")
        }
        await session.receive(.status(requestID: renameID, code: .ok, message: "", language: ""))

        let hash = try await task.value
        XCTAssertEqual(hash, SHA256.hash(data: payload).hexString)
    }
}

private actor ManualPipelineWriter: SFTPWriter {
    private let queue = SFTPPacketQueue()

    func write(_ packet: SFTPPacket) async throws {
        await queue.append(packet)
    }

    /// The next packet, or nil when none arrives for 300 ms.
    func nextPacketIfAny() async throws -> SFTPPacket? {
        try await queue.nextIfAny(within: 0.3)
    }

    func nextPacket() async throws -> SFTPPacket {
        try await queue.next()
    }
}

private extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
