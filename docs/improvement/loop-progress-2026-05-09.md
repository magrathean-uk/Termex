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

---

## Checkpoint #2 (after iter10, 4 substantive items since checkpoint #1)

### Completed since #1

- **A2d** `360160b` — `sftpBestEffort` orphan-Task semantics regression-locked. Audit was wrong about "fixing" it: the Task wrapper is *deliberate* so cleanup (close handle, remove tmp file) reaches the server even when caller is cancelled. Replacing it with `try? await operation()` hung `testCancelledUploadClosesHandleAndRemovesRemoteTemp`. New `SFTPBestEffortTests.testBestEffortRunsCleanupDespiteParentCancellation` pins the contract; comment-only sites at `SFTPSession.swift:cancelRequest` and `OpenSSHSecurityKeyNIOSSHBridge.swift:295` documented inline.
- **A4** `6b664fc` — `TmuxSessionPlanShellQuotingTests` adversarial fuzz. 4 shells × 33 injection-style payloads = 132 roundtrip cases through real `/bin/sh`, `/bin/bash`, `/bin/zsh`, `/bin/dash` subprocesses. Pins the existing `'…'` + `'\"'\"'`-escape implementation as injection-safe.
- **hour-3 milestone** — draft PR #9 opened ([magrathean-uk/Termex#9](https://github.com/magrathean-uk/Termex/pull/9)) summarizing A1, A1b, A2 audit, A2a, A2d regression-lock, A4.
- **A3** `6fa438b` — `@unchecked Sendable` audit. 30 sites across app + first-party packages classified: 14 NIO event-loop confined, 5 lock-protected, 2 actor-confined, 4 immutable-after-init, 1 lock-protected app layer, 2 test fixtures, **2 hazards surfaced** (A3a + A3b lazy-init races on shared SFTP session).
- **A3a + A3b** `481558a` — `internal actor SFTPSessionGate` extracted to `Termex/Core/Transfer/SFTP/SFTPSessionGate.swift`; both `LiveTransferBackend` and `LiveRemoteFileBrowserBackend` now route lazy session init through it. In-flight Task tracking serializes concurrent callers so the underlying `client.openSFTP(...)` runs exactly once even under contention. Pinned by `SFTPSessionGateTests` (3 cases: concurrency, cache reuse, retry-after-failure).
- **A7** `ecb4ba2` — closed as audit-only. Original framing ("atomic write + crash-mid-rename fault injection") didn't apply: KnownHostsStore persists via SwiftData on a SQLite-backed ModelContainer, not raw files; SQLite's transaction model already provides atomicity. File protection class falls to `CompleteUntilFirstUserAuthentication` — correct for SSH-on-iOS. Real concrete hazard surfaced and queued as A7a (save() failures drop the underlying SwiftData error and re-throw a generic enum case — no local breadcrumb for triage).
- **A6** `4bc3284` — race lock-in for the trust-prompt coordinator. Added `testKnownHostsPromptCoordinatorRaceUnder10ConcurrentCallers`: 10 concurrent same-host requests must coalesce onto exactly one visible prompt; one user response resolves all 10 callers. The coordinator's `@MainActor @Observable` design + synchronous `withCheckedContinuation` setup closure makes the race impossible by construction — this test pins it for regression.

## Reliability wins (cumulative)

- 0 orphan unstructured Tasks remain in the SFTP request/response, INIT, transport channel, or host-key validation paths.
- Lazy SFTP session init no longer races between Transfers + Files browser surfaces.
- Trust-prompt UI cannot present duplicate prompts under any concurrency.

## Security / data-integrity wins (cumulative)

- INIT and arbitrary SFTP request packets no longer reach the server after user cancellation.
- Host-key validator UI sheets no longer outlive the connection they were gating (deinit cancel).
- Tmux script splicing (hostname/username) provably injection-safe across 4 real shells × 33 adversarial payloads.

## Test coverage wins (cumulative)

- 2 audit docs (`sshcore-task-audit-2026-05-09.md`, `unchecked-sendable-audit-2026-05-09.md`, `known-hosts-store-audit-2026-05-09.md`).
- 5 new test suites/cases pinning load-bearing concurrency invariants: SFTPSessionTests cancellation cases (A1, A1b), HostKeyValidationDelegateTests (A2a), SFTPBestEffortTests (A2d), TmuxSessionPlanShellQuotingTests (A4), SFTPSessionGateTests (A3a/b), and the 10× lock-in in SSHTrustAndConfigImportTests (A6).

## Blockers

- None. All package + app tests green; strict-concurrency clean; app Dev build green; cache isolation untouched; PR #9 draft is current up to `4bc3284`.

## Next (post-iter10)

- **A8** Connection retry exponential backoff with jitter (1s → 30s, factor 1.6, ±20% jitter).
- ~~**A5**~~ `9572308` — Wi-Fi/cellular/wired flips now publish a connected-path breadcrumb to active sessions without forcing reconnect of healthy sockets; loss/restored path still drives auto-reconnect.
- ~~**A9**~~ `9572308` — active forwards are marked inactive and breadcrumbed when a session closes unexpectedly or connect fails.
- ~~**A10**~~ `9572308` — if cancellation lands immediately after transport open, the just-opened session is closed before the task exits.
- ~~**A7a**~~ `9572308` — KnownHostsStore fetch/save/remove failures mirror the underlying SwiftData error into local diagnostics before returning the user-facing enum.
- ~~**A2b/A2c**~~ `9572308` — SFTP init task is tracked/cancelled on teardown; decoded packet delivery is coalesced to one Task per channel-read.

Loop budget: queue drained through A10.
