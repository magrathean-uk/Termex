import Darwin
import Foundation
import SSHCore

/// Replacing a folder would put a file where the other copy has a folder.
struct FolderMergeError: Error, CustomStringConvertible {
    let name: String

    var description: String {
        "“\(name)” is a file in one copy and a folder in the other, so the existing folder was not changed. Retry and choose Rename."
    }
}

/// A merge failed, and not everything that it had moved could be put back.
struct FolderRestoreError: Error, CustomStringConvertible {
    let folder: String
    /// Where earlier files are that did not get their old place back.
    let savedElsewhere: [URL]
    /// Names of earlier files that could be saved nowhere.
    var unsaved: [String] = []

    var description: String {
        var sentences = ["“\(folder)” was replaced only in part and could not be put back completely."]
        if !savedElsewhere.isEmpty {
            let names = savedElsewhere
                .map { "“\($0.deletingLastPathComponent().lastPathComponent)/\($0.lastPathComponent)”" }
                .joined(separator: ", ")
            sentences.append("Earlier files were kept as \(names).")
        }
        if !unsaved.isEmpty {
            sentences.append("Earlier files that could not be saved: \(unsaved.map { "“\($0)”" }.joined(separator: ", ")).")
        }
        return sentences.joined(separator: " ")
    }
}

/// Moves the files of a downloaded folder into an existing one, all or none.
enum FolderMerge {
    struct Move {
        let staged: URL
        let target: URL
        /// The earlier file is now at `staged`.
        let isExchange: Bool
    }

    /// Files replace those with the same name, and whatever else is in
    /// `destination` stays. After any error but `FolderRestoreError` both
    /// folders are as they were.
    static func merge(_ staged: URL, into destination: URL) throws {
        // Before the first file is moved, because this needs no undoing.
        if let name = try conflict(between: staged, and: destination) {
            throw FolderMergeError(name: name)
        }
        var moves: [Move] = []
        do {
            try moveContents(of: staged, into: destination, moves: &moves)
        } catch {
            try undo(moves, in: destination)
            throw error
        }
    }

    private static func conflict(between staged: URL, and destination: URL) throws -> String? {
        for item in try FileManager.default.contentsOfDirectory(at: staged, includingPropertiesForKeys: nil) {
            let target = destination.appendingPathComponent(item.lastPathComponent)
            guard FileManager.default.fileExists(atPath: target.path) else { continue }
            guard TransferEngine.isFolder(item) == TransferEngine.isFolder(target) else { return item.lastPathComponent }
            if TransferEngine.isFolder(item), let name = try conflict(between: item, and: target) { return name }
        }
        return nil
    }

    private static func moveContents(of staged: URL, into destination: URL, moves: inout [Move]) throws {
        let items = try FileManager.default.contentsOfDirectory(at: staged, includingPropertiesForKeys: nil)
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let target = destination.appendingPathComponent(item.lastPathComponent)
            // Unlike `fileExists`, this also sees a link that leads nowhere.
            let isTaken = (try? FileManager.default.attributesOfItem(atPath: target.path)) != nil
            if TransferEngine.isFolder(item), TransferEngine.isFolder(target) {
                try moveContents(of: item, into: target, moves: &moves)
            } else if isTaken {
                // A folder can have come since the check, and an exchange would move it away.
                guard !TransferEngine.isFolder(item), !TransferEngine.isFolder(target) else {
                    throw FolderMergeError(name: item.lastPathComponent)
                }
                try exchange(item, target)
                moves.append(Move(staged: item, target: target, isExchange: true))
            } else {
                try SFTPClient.publishStagedDownload(temporaryLocalURL: item, localURL: target, overwrite: false)
                moves.append(Move(staged: item, target: target, isExchange: false))
            }
        }
    }

    /// Takes back `moves`, the last one first. An earlier file that cannot
    /// return is saved beside its place or else beside `destination`: the
    /// staging folder, where it is now, does not last.
    static func undo(_ moves: [Move], in destination: URL) throws {
        var isComplete = true
        var savedElsewhere: [URL] = []
        var unsaved: [String] = []
        for move in moves.reversed() {
            guard move.isExchange else {
                do {
                    try SFTPClient.publishStagedDownload(
                        temporaryLocalURL: move.target, localURL: move.staged, overwrite: false
                    )
                } catch {
                    // Without the new file the folder is as it was here.
                    let isGone = (try? FileManager.default.attributesOfItem(atPath: move.target.path)) == nil
                    isComplete = isComplete && isGone
                }
                continue
            }
            if (try? exchange(move.staged, move.target)) != nil { continue }
            let parent = destination.deletingLastPathComponent()
            // The user can have moved or deleted even that one.
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let beside = parent.appendingPathComponent(move.target.lastPathComponent)
            let saved = (try? TransferEngine.publish(move.staged, to: move.target, overwrite: false))
                ?? (try? TransferEngine.publish(move.staged, to: beside, overwrite: false))
            if saved == move.target { continue }
            isComplete = false
            if let saved {
                savedElsewhere.append(saved)
            } else {
                unsaved.append(move.target.lastPathComponent)
            }
        }
        guard isComplete else {
            throw FolderRestoreError(
                folder: destination.lastPathComponent, savedElsewhere: savedElsewhere, unsaved: unsaved
            )
        }
    }

    /// Swaps two files in one step, so that neither is ever missing.
    private static func exchange(_ first: URL, _ second: URL) throws {
        let result = first.withUnsafeFileSystemRepresentation { source in
            second.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else {
                    errno = EINVAL
                    return Int32(-1)
                }
                return renamex_np(source, target, UInt32(RENAME_SWAP))
            }
        }
        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: second.path])
        }
    }
}
