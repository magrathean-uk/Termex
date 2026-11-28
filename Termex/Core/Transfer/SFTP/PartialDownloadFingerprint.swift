import Darwin
import Foundation

/// Size and modification time of a remote file, as reported by SFTP stat.
struct RemoteFileMetadata: Equatable, Sendable {
    let size: UInt64
    let modifiedTime: UInt32?
}

/// The remote file a partial download was started from, stored as an extended
/// attribute on the partial file itself so it lives and dies with the bytes it
/// describes (no persisted model change). A resume is only valid while the
/// remote file still has the same size and modification time.
enum PartialDownloadFingerprint {
    static let attributeName = "uk.magrathean.termex.remote-fingerprint"

    static func read(at url: URL) -> RemoteFileMetadata? {
        var buffer = [UInt8](repeating: 0, count: 64)
        let length = getxattr(url.path, attributeName, &buffer, buffer.count, 0, 0)
        guard length > 0 else { return nil }
        let parts = String(decoding: buffer.prefix(length), as: UTF8.self).split(separator: ":")
        guard parts.count == 2, let size = UInt64(parts[0]) else { return nil }
        if parts[1] == "-" {
            return RemoteFileMetadata(size: size, modifiedTime: nil)
        }
        guard let modifiedTime = UInt32(parts[1]) else { return nil }
        return RemoteFileMetadata(size: size, modifiedTime: modifiedTime)
    }

    /// Records `metadata` on the file at `url`. Failure only means a later
    /// resume restarts from 0, so callers may ignore it.
    @discardableResult
    static func write(_ metadata: RemoteFileMetadata, to url: URL) -> Bool {
        let value = "\(metadata.size):\(metadata.modifiedTime.map(String.init) ?? "-")"
        let bytes = Array(value.utf8)
        return setxattr(url.path, attributeName, bytes, bytes.count, 0, 0) == 0
    }

    static func remove(from url: URL) {
        _ = removexattr(url.path, attributeName, 0)
    }
}
