# Architecture

## Repository map

- `Termex/App/` - app entry, gating, scene wiring
- `Termex/Core/` - SSH, security, storage, sync, diagnostics, transfer
- `Termex/Features/` - onboarding, terminal, servers, settings, keys, known hosts, snippets
- `Termex/UI/` - shared design system and common UI
- `TermexWidgets/` - Live Activity and widget extension
- `Packages/SSHCore/`, `Packages/SSHHybridKEX/`, `Packages/TerminalKit/`, `Packages/ConfigKit/`, `Packages/AgentKit/`, `Packages/MoshCore/` - local packages
- `Packages/SwiftTerm/`, `Packages/swift-nio-ssh/`, `Packages/magrathean-stats/` - vendored packages
- `fuzz/` - parser fuzzing on Linux
- `TermexTests/` - unit and integration coverage
- `TermexUITests/` - UI and marketing screenshot flows
- `scripts/` - live SSH, release, and gate helpers

## Runtime shape

1. `TermexApp` initializes SwiftData, secure storage, sync mode, crypto, and the shared SSH client.
2. `ContentGate` chooses onboarding, demo mode, or the main shell.
3. `RootView` restores the last route when possible.
4. `TerminalScreen` and `TerminalSessionViewModel` resolve auth, tmux attach, and forwards before opening the shell.
5. `KnownHostsPromptCoordinator` serializes host-key trust prompts while `KnownHostsStore` enforces trust at the SSH layer.
6. `DiagnosticsArchiveBuilder` and `TermexArchiveTransfer` package support and migration data.

## Local builds

The everyday commands are in [AGENTS.md](../AGENTS.md#build-and-test). The [runbook](development/runbook.md)
covers setup, live tests and releases. The Xcode project records the version and build number.

## Authorised use

Only connect to systems you own or are explicitly authorised to access. See the
[terms of use](https://magrathean.uk/solutions/termex/terms/) for the full conditions,
including port forwarding and proxying.
