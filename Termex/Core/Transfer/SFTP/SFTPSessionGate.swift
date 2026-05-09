import Foundation
import SSHCore

/// Serialized lazy-init for an `SFTPSession` shared by multiple async
/// callers. Used by transfer/files-browser backends that may receive
/// concurrent calls from different SwiftUI surfaces (Transfers sheet,
/// Files browser, drag-drop) targeting the same SSH connection.
///
/// Without serialization, the bare pattern
///
///     if let session { return session }
///     let opened = try await client.openSFTP(...)
///     session = opened
///
/// allows two concurrent callers to both observe `session == nil`, both
/// kick off `openSFTP`, and both write to `session` — leaking one of the
/// two sessions. This actor closes that race by tracking the in-flight
/// open as a `Task` so subsequent callers await the same Task instead of
/// starting a new one.
internal actor SFTPSessionGate {
    private var session: SFTPSession?
    private var openTask: Task<SFTPSession, Error>?

    /// Returns the cached session, or invokes `opener` and caches its
    /// result. If `opener` throws, the failure is NOT cached — the next
    /// call invokes `opener` again.
    ///
    /// Concurrent callers do not each re-trigger `opener`: the first
    /// caller stores its `Task` in `openTask` synchronously (before the
    /// suspension point), and subsequent callers that enter while that
    /// Task is in flight await its value instead of starting a new one.
    /// Actor reentrancy guarantees that subsequent callers observe the
    /// `openTask` set by the first caller.
    func open(using opener: @Sendable @escaping () async throws -> SFTPSession) async throws -> SFTPSession {
        if let session { return session }
        if let openTask { return try await openTask.value }

        // Synchronous: store the in-flight Task BEFORE the first suspension
        // so the next caller sees it on entry.
        let task = Task { try await opener() }
        openTask = task

        do {
            let opened = try await task.value
            session = opened
            openTask = nil
            return opened
        } catch {
            // Don't cache the failure — let the next call retry.
            openTask = nil
            throw error
        }
    }

    func close() async {
        await session?.close()
        session = nil
        openTask = nil
    }
}
