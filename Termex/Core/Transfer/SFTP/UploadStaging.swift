import Foundation

/// Copies a file that the user chose into the app's own storage, where an
/// upload can still read it after the picker's permission has ended.
enum UploadStaging {
    struct NotEnoughSpace: LocalizedError {
        let needed: Int64

        var errorDescription: String? {
            let size = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
            return "There is not enough free space on this device to prepare the upload (\(size)). "
                + "Free some space, then choose the file again."
        }
    }

    /// `destination` appears only once the copy is complete. A copy that fails
    /// or is cancelled takes the folder of `destination` with it. The source
    /// can be slow or still in the cloud, so call this away from the main actor.
    /// Tests use `beforeCompletion` to look at a copy that has not got its name yet.
    static func copy(
        _ source: URL,
        to destination: URL,
        beforeCompletion: @Sendable () async throws -> Void = {}
    ) async throws {
        let folder = destination.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The user's file can have any name, so no fixed name is safe here.
            let partial = folder.appendingPathComponent(".partial-\(UUID().uuidString)")
            // Safe to share: `cancel()` may be called from any thread.
            nonisolated(unsafe) let coordinator = NSFileCoordinator(filePresenter: nil)
            try await withTaskCancellationHandler {
                try coordinatedCopy(source, to: partial, with: coordinator)
            } onCancel: {
                coordinator.cancel()
            }
            try await beforeCompletion()
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: partial, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func coordinatedCopy(_ source: URL, to partial: URL, with coordinator: NSFileCoordinator) throws {
        var coordinationError: NSError?
        var copied: Result<Void, any Error> = .failure(CancellationError())
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            copied = Result { try copyItem(url, to: partial) }
        }
        try Task.checkCancellation()
        if let coordinationError { throw coordinationError }
        try copied.get()
    }

    private static func copyItem(_ source: URL, to partial: URL) throws {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .volumeIdentifierKey])
        let folder = partial.deletingLastPathComponent()
        let ownVolume = try folder.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let isOnOwnVolume = ownVolume.map { values.volumeIdentifier?.isEqual($0) == true } ?? false
        guard values.isRegularFile == true, !isOnOwnVolume else {
            // On its own volume a file is cloned, which takes no time and no space.
            let fileManager = FileManager()
            let stopsWhenCancelled = CopyStopper()
            fileManager.delegate = stopsWhenCancelled
            try withExtendedLifetime(stopsWhenCancelled) {
                try fileManager.copyItem(at: source, to: partial)
            }
            return
        }

        let size = Int64(values.fileSize ?? 0)
        let capacity = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        // Zero means that the volume does not say.
        if let capacity, capacity > 0, capacity < size { throw NotEnoughSpace(needed: size) }

        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let writer = try FileHandle(forWritingTo: partial)
        defer { try? writer.close() }
        var isAtEnd = false
        while !isAtEnd {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let chunk = try reader.read(upToCount: 1024 * 1024), !chunk.isEmpty else {
                    isAtEnd = true
                    return
                }
                try writer.write(contentsOf: chunk)
            }
        }
    }

    /// Ends the copy of a folder between two of its files.
    private final class CopyStopper: NSObject, FileManagerDelegate {
        func fileManager(_ fileManager: FileManager, shouldCopyItemAt srcURL: URL, to dstURL: URL) -> Bool {
            !Task.isCancelled
        }
    }
}
