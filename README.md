# Termex

Termex is an iOS SSH client built around reliable terminal work on real servers. The core promise is tmux-backed continuity: connect, disconnect, relaunch, and reattach without losing the session.

## Canonical docs

- [Agent guide](./AGENTS.md)
- [Runbook](./RUNBOOK.md)

## Repo map

- `Termex/App/` - app entry, gating, scene wiring
- `Termex/Core/` - SSH, security, storage, sync, diagnostics, transfer
- `Termex/Features/` - onboarding, terminal, servers, settings, keys, known hosts, paywall, snippets
- `Termex/UI/` - shared design system and common UI
- `Packages/SSHCore/`, `Packages/TerminalKit/`, `Packages/ConfigKit/`, `Packages/AgentKit/` - local packages
- `TermexTests/` - unit and integration coverage
- `TermexUITests/` - UI and marketing screenshot flows
- `scripts/` - live SSH, release, and gate helpers

## Runtime shape

1. `TermexApp` initializes SwiftData, secure storage, sync mode, crypto, and the shared SSH client.
2. `ContentGate` chooses onboarding, paywall, or the main shell.
3. `RootView` restores the last route when possible.
4. `TerminalScreen` and `TerminalSessionViewModel` resolve auth, tmux attach, and forwards before opening the shell.
5. `KnownHostsPromptCoordinator` serializes host-key trust prompts while `KnownHostsStore` enforces trust at the SSH layer.
6. `DiagnosticsArchiveBuilder` and `TermexArchiveTransfer` package support and migration data.

## Notes

- Secrets stay in Keychain-backed storage. Syncable metadata is separate from device-local secrets.
- Known-host validation is required before connect.
- The checked-in StoreKit config lives at `Termex/Resources/Products.storekit`.
- Local development usually runs the `Termex (Dev)` scheme.
