# Architecture and local builds

## Repository map

- `Termex/App/` - app entry, gating, scene wiring
- `Termex/Core/` - SSH, security, storage, sync, diagnostics, transfer
- `Termex/Features/` - onboarding, terminal, servers, settings, keys, known hosts, snippets
- `Termex/UI/` - shared design system and common UI
- `TermexWidgets/` - Live Activity and widget extension
- `Packages/SSHCore/`, `Packages/TerminalKit/`, `Packages/ConfigKit/`, `Packages/AgentKit/` - local packages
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

Local build and test commands use shared DerivedData and SwiftPM cache paths. Source the
workstation-local environment file or override it with `TERMEX_BUILD_ENV`:

```bash
source "${TERMEX_BUILD_ENV:-./build-env.sh}"
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

See the [runbook](development/runbook.md) for the full build, test, and release
workflow. The Xcode project records the build and version used by
`scripts/release_to_asc.sh`; listing text is in
[App Store metadata](../marketing/app-store/).

## Authorised use

Only connect to systems you own or are explicitly authorised to access. See the
[terms of use](https://magrathean.uk/solutions/termex/terms/) for the full conditions,
including port forwarding and proxying.
