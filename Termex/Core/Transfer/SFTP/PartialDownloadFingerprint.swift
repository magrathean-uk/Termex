import Darwin
import Foundation

/// Size and modification time of a remote file, from SFTP STAT or FSTAT.
struct RemoteFileMetadata: Equatable, Sendable {
    let size: UInt64
    let modifiedTime: UInt32?
}

/// The remote file whose bytes a partial download holds, stored as an
/// extended attribute on the partial file itself so it lives and dies with
/// those bytes (no persisted model change). It is written only from FSTAT of
/// the opened handle (`tag`). A resume is only valid while the remote file
/// still has the same size and modification time, so only metadata with both
/// is ever recorded.
enum PartialDownloadFingerprint {
    static let attributeName = "uk.magrathean.termex.remote-fingerprint"

    static func read(at url: URL) -> RemoteFileMetadata? {
        var buffer = [UInt8](repeating: 0, count: 64)
        let length = getxattr(url.path, attributeName, &buffer, buffer.count, 0, 0)
        guard length > 0 else { return nil }
        let parts = String(decoding: buffer.prefix(length), as: UTF8.self).split(separator: ":")
        guard parts.count == 2, let size = UInt64(parts[0]), let modifiedTime = UInt32(parts[1]) else { return nil }
        return RemoteFileMetadata(size: size, modifiedTime: modifiedTime)
    }

    /// Records `metadata` on the file at `url`; metadata without a
    /// modification time is not recorded. Failure only means a later resume
    /// restarts from 0, so callers may ignore it.
    @discardableResult
    static func write(_ metadata: RemoteFileMetadata, to url: URL) -> Bool {
        guard let modifiedTime = metadata.modifiedTime else { return false }
        let value = "\(metadata.size):\(modifiedTime)"
        let bytes = Array(value.utf8)
        return setxattr(url.path, attributeName, bytes, bytes.count, 0, 0) == 0
    }

    /// Tags the partial with the file it now holds bytes of (FSTAT of the
    /// opened handle). Without both a size and a modification time, or if the
    /// tag cannot be written, the partial is left untagged so the next
    /// attempt restarts from 0.
    static func tag(_ url: URL, size: UInt64?, modifiedTime: UInt32?) {
        guard let size, let modifiedTime,
              write(RemoteFileMetadata(size: size, modifiedTime: modifiedTime), to: url)
        else {
            remove(from: url)
            return
        }
    }

    static func remove(from url: URL) {
        _ = removexattr(url.path, attributeName, 0)
    }
}
