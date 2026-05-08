# AGENTS.md

Read in this order:

- [Root AGENTS](/Users/bolyki/dev/source/AGENTS.md)
- [Agent index](/Users/bolyki/dev/source/AGENT_INDEX.md)
- [README](./README.md)
- [Runbook](./RUNBOOK.md)
- `Termex.xcodeproj/xcshareddata/xcschemes/`

Rules:

- Source `/Users/bolyki/dev/source/build-env.sh` before build, test, or release work.
- Keep secrets in Keychain or structured local `~/dev/creds/` material, never in repo docs or source.
- Preserve strict-concurrency assumptions, known-host enforcement, and tmux resume behavior.
- Treat local packages and vendored SSH code as source of truth; do not edit generated Xcode state unless the task needs it.
- Run `Packages/SSHCore` and `Packages/TerminalKit` tests when touching transport or terminal code.
- Keep live SSH fixtures and `/tmp/termex-ui-test-config.plist` local only.

## Telemetry

- Do not add Sentry or external crash telemetry. Keep diagnostics local unless a repo runbook says otherwise.
