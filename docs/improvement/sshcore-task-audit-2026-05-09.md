# SSHCore Task audit — 2026-05-09

Catalogue of every `Task { ... }`, `Task.detached { ... }`, and `group.addTask { ... }` across `Packages/SSHCore/Sources/SSHCore/`. Each entry classifies the construct, calls out the cancellation/ordering hazard (if any), and proposes a follow-up where structural treatment is warranted.

Method: `grep -rn "Task {" Packages/SSHCore/Sources/SSHCore/`, then read each site for surrounding context (parent isolation, cancellation propagation, lifetime, idempotency).

## Summary

| Class | Count | Notes |
|---|---|---|
| Structured (`group.addTask`) | 4 | All inside `withThrowingTaskGroup`. Inherit cancellation. ✓ |
| Tracked unstructured (`let task = Task { ... }` with explicit `cancel()`) | 1 | A1 fix (SFTPSession:261). ✓ |
| **Orphan unstructured** — needs structural treatment | 4 | A1b, A2a, A2b, A2c (see follow-ups) |
| Justified fire-and-forget — needs comment | 3 | onCancel spawn, NIO handler `fail()` calls |
| `Task.detached` — sync→async bridge | 1 | OpenSSH security-key signer; deliberate, deserves comment |
| Anti-pattern (pointless wrapper) | 1 | `bestEffort` Task wrapper — A2d |

Total: 14 sites. 4 already-correct, 1 fixed (A1), 4 to fix structurally, 4 to comment-only, 1 anti-pattern to remove.

## Site-by-site

### Structured ✓

#### `SSHClient.swift:863, 866` — `withTimeout(seconds:operation:)`

```swift
try await withThrowingTaskGroup(of: T.self) { group in
    group.addTask { try await operation() }
    group.addTask {
        try await Task.sleep(nanoseconds: delay)
        throw SSHCoreError.timeout
    }
    ...
    group.cancelAll()
    return result
}
```

Textbook structured-timeout pattern. Both children inherit cancellation; `cancelAll()` tears down the loser. ✓

#### `SFTPClient.swift:87` — `group.addTask { [session] in ... }`

Inside `withThrowingTaskGroup`. Structured ✓.

### Tracked unstructured ✓

#### `SFTPSession.swift:261` — `let writeTask = Task { ... }` (A1 fix)

Stored on the `Pending` entry; cancelled from `cancelRequest(id:)` on parent cancellation. Test coverage: `testCancellingRequestPropagatesCancellationToWriter`. ✓

### Orphan unstructured — needs structural treatment

#### `SFTPSession.swift:45` — `Task { try await writer.write(.initialize(...)) }` — **follow-up A1b**

Already noted in loop-log. The `initialize()` method has no `withTaskCancellationHandler` at all, so a parent cancel during initialize hangs forever. Same fix shape as A1: track the write Task on the session, cancel from a `withTaskCancellationHandler` `onCancel` block, plumb cancellation to `failInitialization`.

#### `SSHClient.swift:1193` — host-key validation Task — **follow-up A2a**

```swift
Task {
    do {
        try await validator.validate(host: self.host, key: hostKey)
        eventLoop.execute { validationCompletePromise.succeed(()) }
    } catch {
        eventLoop.execute { validationCompletePromise.fail(error) }
    }
}
```

`validator.validate` is user-provided code (typically a UI prompt awaiting trust decision). The Task is unstructured: when the NIO channel goes inactive mid-prompt, this Task is NOT cancelled and the validator continues running. The promise calls are idempotent (late `succeed`/`fail` is dropped) so wire-state stays consistent, but the validator (and any UI it controls) keeps running with no upstream consumer. Resource leak; UI can get stuck in a "trust this host?" sheet for a connection that's already dead.

Fix: store the Task reference on the channel handler; cancel it in `channelInactive`/`errorCaught`.

#### `SSHClient.swift:1730` — SFTP `session.initialize()` spawn from `userInboundEventTriggered(ChannelSuccessEvent)` — **follow-up A2b**

```swift
case is ChannelSuccessEvent:
    Task {
        do {
            try await self.session.initialize()
            self.complete(.success(self.session))
        } catch {
            self.complete(.failure(error))
            await self.session.close()
        }
    }
```

NIO channel handlers are sync — bridging to `await session.initialize()` requires unstructured spawn. Channel teardown elsewhere already calls `session.fail(...)` which resumes the initialize continuation, so the deadlock is broken there. But once A1b lands and `initialize()` becomes properly cancellable, this Task should be cancelled on `channelInactive` to short-circuit cleanly instead of relying on `fail()`.

Fix: after A1b, store the Task reference and cancel it from `channelInactive`/`errorCaught`/`channelRead error path`.

#### `SSHClient.swift:1756, 1761, 1770, 1778` — packet-receive + session-fail spawns from NIO handler — **follow-up A2c**

```swift
case .channel:
    while let packet = try SFTPPacket.decode(framed: &buffer) {
        Task { await self.session.receive(packet) }     // line 1756
    }
} catch {
    Task { await self.session.fail(error) }              // line 1761
    ...
}
// channelInactive
Task { await self.session.fail(SFTPError.channelClosed) }  // line 1770
// errorCaught
Task { await self.session.fail(error) }                    // line 1778
```

Each call is fire-and-forget delivery to the SFTPSession actor. `receive(_:)` and `fail(_:)` never block on outbound work. **Ordering note:** N packets in one channel read spawn N Tasks. Each Task suspends on the actor's serial executor; per Swift Concurrency, the order of resumption from the actor's queue depends on enqueue order, which depends on Task scheduling. In practice on a single global executor this is FIFO, but the spec doesn't guarantee it. Since `SFTPSession.receive` is keyed by request ID (each pending request resumes by ID, not by arrival order), packet reordering is harmless for correctness — but the per-packet Task spawn is unnecessary overhead.

Justified, but should:
1. Coalesce the per-packet spawns into a single `Task { for packet in packets { await receive(packet) } }` per channel read — reduces Task-creation overhead.
2. Add a justifying comment explaining the fire-and-forget intent for the `fail()` callsites.

Fix: refactor packet-receive loop into one Task; comment the three `fail()` spawns.

### Justified fire-and-forget — comment only

#### `SFTPSession.swift:273` — `Task { await self.cancelRequest(id:) }` from `onCancel`

```swift
} onCancel: {
    Task {
        await self.cancelRequest(id: id)
    }
}
```

`onCancel` is a synchronous closure (`@Sendable () -> Void`) — it cannot await. Spawning a Task to hop to the actor and run `cancelRequest(id:)` is the standard pattern. Fire-and-forget is correct: this runs on the parent's cancellation, the parent's cancellation is already a terminal event for the request, and `cancelRequest` is idempotent.

Action: add a one-line `// Task is the only way to call an isolated method from a sync onCancel closure.` comment.

#### `OpenSSHSecurityKeyNIOSSHBridge.swift:295` — `Task.detached(priority: .userInitiated) { ... signer.sign(...); semaphore.signal() }`

```swift
Task.detached(priority: .userInitiated) {
    do {
        resultBox.set(.success(try await signer.sign(message: message)))
    } catch {
        resultBox.set(.failure(error))
    }
    semaphore.signal()
}
guard semaphore.wait(timeout: .now() + 60) == .success else { ... }
```

Sync→async bridge for an OpenSSH security-key signing callback. The caller is sync (NIO-SSH plumbing) and uses a `DispatchSemaphore` to block. `Task.detached` is correct because:
- We're not in an async context, so a regular `Task {}` would still be unstructured.
- We *want* the work to NOT inherit the (non-existent) caller's cancellation — there is none to inherit.
- Detached makes the priority intent explicit (`.userInitiated`).

The 60-second timeout caps the worst case. 

Action: add a justifying comment explaining the sync-bridge intent.

### Anti-pattern — remove

#### `SFTPClient.swift:644` — `bestEffort` wrapper — **follow-up A2d**

```swift
private func bestEffort(_ operation: @escaping @Sendable () async throws -> Void) async {
    _ = try? await Task {
        try await operation()
    }.value
}
```

The `Task { ... }.value` wrapper here is functionally equivalent to `try? await operation()` for the success path. **But it has a subtle anti-feature:** the unstructured `Task` shields `operation()` from caller cancellation. If the caller's task is cancelled while `bestEffort` is in flight, `await Task.value` *itself* throws `CancellationError`, which is then swallowed by `try?`. Meanwhile, the inner Task keeps running through to completion — exactly the same orphan-write problem A1 fixed, just one floor up.

Used 8× in SFTPClient.swift (lines 110, 114, 157, 225, 278, 338, 373, 377) for cleanup work like closing a handle on error. If a transfer is cancelled mid-cleanup, the cleanup keeps running with no upstream consumer; in the worst case it still acquires the SFTP session actor and runs further `request()` calls, which **after A1's fix** will at least cancel themselves cleanly. Pre-A1 this was holding the channel open after cancellation.

Fix: simplify `bestEffort` to `try? await operation()`. This:
- Honors caller cancellation (failure path: cancellation throws, `try?` swallows — same surface behavior, but the operation was actually cancelled).
- Removes one orphan Task per cleanup invocation.

Worth a TDD test: spawn a long-running cleanup, cancel parent, assert cleanup was cancelled (mirror of `testCancellingRequestPropagatesCancellationToWriter`).

## Follow-up queue

In priority order, to schedule against this loop:

- **A1b** — `SFTPSession.initialize()` orphan + missing `withTaskCancellationHandler`. (already in loop-log)
- **A2a** — host-key validation Task cancellation on channel teardown.
- **A2b** — SFTP-initialize Task cancellation on channel teardown (depends on A1b).
- **A2c** — coalesce per-packet receive Task spawns into one per channel-read; comment `fail()` spawns.
- **A2d** — simplify `bestEffort` wrapper; honors caller cancellation (TDD).

The two comment-only items (SFTPSession:273, OpenSSHSecurityKeyNIOSSHBridge:295) can be folded into A2d's commit for context grouping.
