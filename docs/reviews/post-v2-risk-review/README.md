# Post-v2 Residual Risk Pack

Baseline: post-remediation dirty worktree on 2026-05-01.

This pack replaces the original post-v2 risk review. Entries below are only things that may still be wrong after the fixes and verification pass.

## Files

- [Transfer and SFTP residual risks](01-transfer-sftp-risks.md)
- [SSH trust and config residual risks](02-ssh-trust-config-risks.md)
- [Onboarding and server auth residual risks](03-onboarding-server-auth-risks.md)
- [Terminal session residual risks](04-terminal-session-risks.md)
- [Test, release, and doc residual risks](05-test-release-doc-risks.md)
- [Accessibility and UI residual risks](06-accessibility-ui-risks.md)

## Current Highest Residual Risks

- Release proof is now explicit in workflow inputs, but still weaker than a hard CI dependency on Apple archive artifacts.
- Live test fixtures still depend on local QEMU tooling and fixture images being present.
- The standalone live SFTP test still skips when run directly without fixture environment variables; the full gate now exports them from the VM login bundle.
- Reconnect waiting-state and transfer accessibility now have focused regression tests, but deeper transport-harness coverage is still desirable.
