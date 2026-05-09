# Termex hardening loop — iteration log

One line per iteration: `HH:MM | task-id | result | metric-delta | commit-sha`.

## 2026-05-09

07:05 | A1 | green | 1→0 orphan write Tasks per SFTP request | 3b94401
07:38 | A2 | green | 14 Task sites classified, 4 follow-ups queued | fbe5071
08:02 | A1b | green | initialize() hang→cancel-throws within ms; orphan INIT packet eliminated | 31db494
08:13 | A2a | green | host-key validator Task cancelled on delegate deinit; UI prompt zombies eliminated | 2dd5958

### Follow-ups discovered while doing A1 / A2 / A1b
- ~~**A2a**~~ ✅ DONE in `2dd5958`
- **A2b** SFTP-initialize Task at `SSHClient.swift:1730` should be tracked + cancelled on channel teardown after A1b lands.
- **A2c** Per-packet receive Task spawn at `SSHClient.swift:1756` — coalesce into one Task per channel read; comment the `fail()` spawns.
- **A2d** `bestEffort` wrapper at `SFTPClient.swift:644` shields cleanup from cancellation (same orphan-Task hazard A1 fixed, one floor up). Simplify to `try? await operation()` with TDD around cancellation propagation. Fold comment-only sites (SFTPSession:273, OpenSSHSecurityKeyNIOSSHBridge:295) into this commit.
