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
    /// Tells an open that was in flight during a `close()` that its session is no longer wanted.
    private var closeCount = 0

    deinit {
        // An owner can go away without calling `close()`, for example a file
        // browser that was swiped away. Its channel must not stay open.
        guard let session else { return }
        Task { await session.close() }
    }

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

        let closesBefore = closeCount
        let task: Task<SFTPSession, Error>
        if let openTask {
            task = openTask
        } else {
            // Synchronous: store the in-flight Task BEFORE the first suspension
            // so the next caller sees it on entry.
            task = Task { try await opener() }
            openTask = task
        }

        let opened: SFTPSession
        do {
            opened = try await task.value
        } catch {
            // Don't cache the failure — let the next call retry.
            if openTask == task { openTask = nil }
            // `close()` cancels the open; the caller itself was not cancelled.
            throw closeCount == closesBefore ? error : SFTPError.channelClosed
        }
        // `close()` ends a session that arrives after it.
        guard closeCount == closesBefore else { throw SFTPError.channelClosed }
        // The first caller to resume caches the session; by the time a later
        // one does, it may already have been discarded.
        if openTask == task {
            session = opened
            openTask = nil
        }
        return opened
    }

    /// Forgets a session whose connection has gone, so that the next `open`
    /// starts a new one. A session that has been replaced already is left
    /// alone: callers that fail together share one reopen.
    func discard(_ dead: SFTPSession) {
        guard session === dead else { return }
        session = nil
        // Returns the lease on the connection. Not awaited, so that a dead
        // channel cannot hold up the reopen.
        Task { await dead.close() }
    }

    /// Ends the current session and gives up one that is still opening,
    /// without waiting for that open, which can stall. A later `open` starts
    /// a new session.
    func close() async {
        closeCount += 1
        let current = session
        let pending = openTask
        session = nil
        openTask = nil
        if let pending {
            pending.cancel()
            Task {
                guard let late = try? await pending.value else { return }
                await late.close()
            }
        }
        await current?.close()
    }
}
