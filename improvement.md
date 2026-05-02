# Termex Post-v2 Residual Risk Review

Baseline: post-remediation dirty worktree on 2026-05-01.

This replaces the original architecture rebuild roadmap and the first post-v2 risk pack. It records only things that may still be wrong after the remediation and verification pass.

## Review Pack

- [Transfer and SFTP residual risks](docs/reviews/post-v2-risk-review/01-transfer-sftp-risks.md)
- [SSH trust and config residual risks](docs/reviews/post-v2-risk-review/02-ssh-trust-config-risks.md)
- [Onboarding and server auth residual risks](docs/reviews/post-v2-risk-review/03-onboarding-server-auth-risks.md)
- [Terminal session residual risks](docs/reviews/post-v2-risk-review/04-terminal-session-risks.md)
- [Test, release, and doc residual risks](docs/reviews/post-v2-risk-review/05-test-release-doc-risks.md)
- [Accessibility and UI residual risks](docs/reviews/post-v2-risk-review/06-accessibility-ui-risks.md)

## Current Priority

1. Replace manual Sentry evidence inputs with CI-enforced Apple build/deploy artifact gating.
2. Extend reconnect coverage from waiting-state UI to a transport-level held-output-task harness.
