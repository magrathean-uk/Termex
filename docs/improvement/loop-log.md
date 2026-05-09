# Termex hardening loop — iteration log

One line per iteration: `HH:MM | task-id | result | metric-delta | commit-sha`.

## 2026-05-09

07:05 | A1 | green | 1→0 orphan write Tasks per SFTP request | 3b94401
07:38 | A2 | green | 14 Task sites classified, 4 follow-ups queued | fbe5071
08:02 | A1b | green | initialize() hang→cancel-throws within ms; orphan INIT packet eliminated | 31db494
08:13 | A2a | green | host-key validator Task cancelled on delegate deinit; UI prompt zombies eliminated | 2dd5958
09:58 | A2d | green | regression test pins sftpBestEffort orphan-Task semantics; audit corrected | 360160b
10:04 | A4 | green | shellQuoted fuzz pinned: 4 shells × 33 payloads = 132 roundtrip cases | 6b664fc
10:21 | hour-3 | green | draft PR #9 opened summarizing A1, A1b, A2, A2a, A2d, A4 | (no commit)
10:23 | A3 | green | 30 @unchecked Sendable sites classified; 2 hazards queued (A3a, A3b) | 6fa438b
10:32 | A3a+A3b | green | SFTPSessionGate closes lazy-init race in TransferEngine + RemoteFileBrowser | 481558a
10:50 | A7 | closed | original framing doesn't apply (SwiftData not raw file); A7a queued for save-error logging | ecb4ba2
11:01 | A6 | green | 10× concurrent same-host trust-prompt coalesce pinned by regression test | 4bc3284
11:14 | A8 | green | ExponentialBackoff helper + 8 deterministic test cases; A8a queued for wire-up | fb6975b
21:56 | A8a | green | openShell/openSFTP/executeCommand/startForward single retry now sleeps via ExponentialBackoff; helper injection test added | 4a196c8
22:18 | A2b+A2c+A5+A7a+A9+A10 | green | SFTP init task tracked/cancelled; packet receive coalesced; known-host failures mirrored; path flips breadcrumbed; forwards marked inactive; cancelled transport closed | 9572308

### Follow-ups discovered while doing A1 / A2 / A1b
- ~~**A2a**~~ ✅ DONE in `2dd5958`
- ~~**A2b**~~ ✅ DONE in `9572308`
- ~~**A2c**~~ ✅ DONE in `9572308`
- ~~**A2d**~~ ✅ CLOSED in `360160b` — audit was wrong, `sftpBestEffort` orphan-Task pattern is deliberate (cleanup must reach server even when caller is cancelled). Locked by regression test; comment-only sites folded in.

### Pivots

- **iter5 pivot**: tried A2b (SFTP-init Task on channel teardown) but the existing `await session.fail(...)` cascade post-A1b already routes cancellation through to the writer — couldn't construct a TDD-failing-first test that distinguished pre vs post. Reverted that attempt and pivoted to A2d. A2b stays in queue as a structural/cleanliness improvement to revisit if a behavioral hazard surfaces.
