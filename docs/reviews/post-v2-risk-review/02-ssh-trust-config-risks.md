# SSH Trust and Config Residual Risks

Baseline: post-remediation dirty worktree on 2026-05-01.

## Medium

### SSHFP resolver depends on a public DNS-over-HTTPS endpoint

Severity: Medium

Risk: SSHFP validation now uses a live DNS-over-HTTPS resolver, but availability and policy depend on the external resolver endpoint.

Evidence:

- Runtime default now uses the live SSHFP resolver.
- Tests prove the default resolver is no longer empty, not that every network environment allows the endpoint.

Why it matters: Users with restricted networks can see SSHFP validation fall back or fail differently than expected.

Fix signal: Add timeout/error copy specific to SSHFP lookup failure, and consider configurable resolver policy.

Verification: Add tests for resolver timeout, non-AD DNS replies, malformed answers, and blocked network behavior.

## Low

### VM fixture secrets are local-only but still written to a temp plist

Severity: Low

Risk: The VM matrix plist now uses restrictive permissions, but it still contains live fixture secrets while tests run.

Evidence:

- Local observed mode after rerun was `600`.
- The plist remains at a fixed temp path for UI test discovery.

Why it matters: Fixed-path secret files are easier to accidentally inspect, archive, or leave behind.

Fix signal: Move the plist into a private temp directory and clean it after test completion.

Verification: Add a script trap that removes the plist and validates no broader permissions before running UI tests.
