# Transfer and SFTP Residual Risks

Baseline: post-remediation dirty worktree on 2026-05-01.

## Medium

### Standalone live SFTP test can skip while matrix coverage passes

Severity: Medium

Risk: The standalone live SFTP integration test still depends on `TERMEX_UI_TEST_LIVE_HOST`, `TERMEX_UI_TEST_LIVE_USERNAME`, and `TERMEX_UI_TEST_KEY_TEXT`. The full gate exports those values from the VM login bundle, but a direct package-test invocation can still skip it.

Evidence:

- Direct `swift test --filter LiveSFTPIntegrationTests` skips without fixture environment values.
- The full gate now exports a live fixture before the SFTP live command.
- The four-VM SFTP matrix passed after VM setup.

Why it matters: A reviewer could read the standalone skip as missing coverage, or miss that the matrix path is the authoritative coverage path.

Fix signal: Add a small wrapper for direct package use, or document that the full gate is the required live-transfer command.

Verification: Run the feature gate from a clean shell and assert no required transfer test is skipped unexpectedly.

## Low

### Transfer history remains local-only but still stores sensitive paths

Severity: Low

Risk: Transfer history is no longer in the synced model configuration, but local records still include local and remote paths.

Evidence:

- Server deletion now purges matching transfer history.
- Transfer history remains useful in the app, so paths are still persisted locally.

Why it matters: Local backups, device compromise, or diagnostics capture could expose path names.

Fix signal: Decide whether transfer history should redact path components, age out entries, or expose a clear retention setting.

Verification: Add a product/privacy test or doc check for transfer-history retention behavior.
