# Termex hardening loop — iteration log

One line per iteration: `HH:MM | task-id | result | metric-delta | commit-sha`.

## 2026-05-09

07:05 | A1 | green | 1→0 orphan write Tasks per SFTP request | 3b94401
07:38 | A2 | green | 14 Task sites classified, 4 follow-ups queued | fbe5071

### Follow-ups discovered while doing A1 / A2

- **A1b** `SFTPSession.initialize()` (line 37–49) has the same orphan-Task pattern AND lacks `withTaskCancellationHandler` entirely. Cancelling a parent task during initialize hangs the await forever until the writer eventually completes and `failInitialization` resumes the continuation.
- **A2a** Host-key validation Task at `SSHClient.swift:1193` not cancelled on channel teardown — UI prompt zombies. See audit doc.
- **A2b** SFTP-initialize Task at `SSHClient.swift:1730` should be tracked + cancelled on channel teardown after A1b lands.
- **A2c** Per-packet receive Task spawn at `SSHClient.swift:1756` — coalesce into one Task per channel read; comment the `fail()` spawns.
- **A2d** `bestEffort` wrapper at `SFTPClient.swift:644` shields cleanup from cancellation (same orphan-Task hazard A1 fixed, one floor up). Simplify to `try? await operation()` with TDD around cancellation propagation. Fold comment-only sites (SFTPSession:273, OpenSSHSecurityKeyNIOSSHBridge:295) into this commit.
