# Termex hardening loop — 2026-05-09 progress

Snapshot at first 4-commit checkpoint (after A1 → A2 → A1b → A2a).

## Completed

- **A1** `3b94401` — `SFTPSession.request(_:id:path:)` no longer leaks orphan write Tasks past parent cancellation.
- **A2** `fbe5071` — full audit of every Task / Task.detached / group.addTask in `Packages/SSHCore/Sources/SSHCore/`. 14 sites classified; 5 follow-ups queued (A1b ✓, A2a ✓, A2b, A2c, A2d).
- **A1b** `31db494` — `SFTPSession.initialize()` wrapped in `withTaskCancellationHandler`; orphan INIT-write Task tracked + cancelled; redundant `await self.f...()` calls cleaned up across both inner Task closures.
- **A2a** (this commit) — `HostKeyValidationDelegate.validateHostKey` Task now captured locally and cancelled in deinit; killing the channel mid-trust-prompt no longer leaves a UI-prompt zombie running on the user-supplied validator.

## Reliability wins

- 0 orphan unstructured Tasks remain in the SFTP request/response and INIT paths; cancellation propagates to the writer instead of letting packets flush after the user gave up.
- Host-key validator's lifetime tied to the NIO channel via `HostKeyValidationDelegate.deinit` — pinning of `self` was preventing the cycle from closing.

## Security / data-integrity wins

- INIT packet no longer reaches an SFTP server after the user cancels (was a silent server-side state change with no client-side observation).
- Validator (typically a UI trust-prompt sheet) cannot outlive the connection it is gating.

## Blockers

- None. All package tests + app-Dev build green; strict-concurrency clean; cache isolation untouched (still `-termex` everywhere).

## Next

- **A2b** SFTP-initialize Task on `SSHClient.swift:1730` — needs the same deinit-style fix; A1b is its prerequisite (now done).
- **A2c** Coalesce per-packet receive Task spawn loop + comment the three `fail()` spawns.
- **A2d** `bestEffort` wrapper anti-pattern in `SFTPClient.swift:644` — TDD cancellation propagation; fold in the comment-only sites.
- After Phase A is fully drained: A3 `@unchecked Sendable` audit, A4 `TmuxSessionPlanShellQuotingTests`, A5 network-change reconnect.
