# Terminal Session Residual Risks

Baseline: post-remediation dirty worktree on 2026-05-01.

## Low

### Reconnect wait path now has dedicated retry-state regression coverage

Severity: Low

Risk: Reconnect now surfaces a retryable waiting state instead of silently no-oping. A full held-output-task harness is still hard to model, but the visible waiting-state contract now has a dedicated test.

Evidence:

- `RuntimeReliabilityTests.testManualReconnectShowsWaitingStateWhenPreviousSessionStaysOpen` asserts the waiting status and reconnect prompt.
- Focused run passed on 2026-05-02.

Why it matters: Future refactors now trip a focused regression test before reconnect UI silently degrades.

Fix signal: Keep the test in the targeted reliability lane and extend with a transport-level held-output-task harness when available.

Verification: Continue running the focused runtime reliability test in pre-merge checks.

## Low

### Local transport escape handling intentionally drops navigation sequences

Severity: Low

Risk: Local terminal mode drops known escape sequences instead of implementing line editing/navigation behavior.

Evidence:

- Tests prove arrow escape sequences no longer insert printable tails.

Why it matters: This is safer than corrupting command input, but users may expect local history navigation later.

Fix signal: If local shell emulation grows, replace drop-only behavior with explicit local line editor support.

Verification: Add local-mode tests for Home, End, Delete, and history navigation before exposing those behaviors.
