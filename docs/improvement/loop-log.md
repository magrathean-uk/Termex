# Termex hardening loop — iteration log

One line per iteration: `HH:MM | task-id | result | metric-delta | commit-sha`.

## 2026-05-09

07:05 | A1 | green | 1→0 orphan write Tasks per SFTP request | 3b94401

### Follow-ups discovered while doing A1

- **A1b** `SFTPSession.initialize()` (line 37–49) has the same orphan-Task pattern AND lacks `withTaskCancellationHandler` entirely. Cancelling a parent task during initialize hangs the await forever until the writer eventually completes and `failInitialization` resumes the continuation. Track separately — same fix shape (track Task, wrap in cancellation handler) but the call site is rare (once per SFTP session) so lower priority than other Phase A items.
