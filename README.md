<p align="center">
  <img src="https://raw.githubusercontent.com/magrathean-uk/magrathean-uk/main/assets/icons/termex.png" width="96" height="96" alt="">
</p>

<h1 align="center">Termex</h1>

<p align="center">An iOS SSH client built around reliable terminal work on real servers, with tmux-backed session continuity.</p>

<p align="center">
  <a href="https://magrathean.uk/solutions/termex/">Website</a> ·
  <a href="docs/index.md">Documentation</a> ·
  <a href="https://magrathean.uk/solutions/termex/privacy/">Privacy</a>
</p>

## Overview

Termex uses tmux to keep server sessions available when you disconnect or relaunch the app.
The Xcode project records the build and version used by `scripts/release_to_asc.sh`.
Find the published version in the [App Store listing](https://apps.apple.com/app/id6759266993)
and the listing text in [App Store metadata](marketing/app-store/).

## Features

- Native terminal sessions with tmux attach and resume.
- iOS 27 support with native Liquid Glass terminal sheets and Face ID for App Lock.
- Native SFTP file transfer (Full Access). See the [file transfer guide](docs/guides/file-transfer.md).
- Jump hosts, port forwarding, SOCKS5 proxying, and agent forwarding.
- Tailnet import and known-host trust with explicit prompts for unknown or changed keys.
- Local secrets in Keychain-backed storage, with an optional Apple/iCloud sync mode for
  non-secret metadata.

## Full Access

Termex offers a seven-day trial of every app feature, followed by an optional
$9.99 one-time Full Access purchase (US price; local prices vary). The trial has
no automatic charge. Basic SSH with two saved servers remains free after expiry.
Existing active subscriptions and previous Full Access purchases are honoured.

## Getting started

Local build and test commands use shared DerivedData and SwiftPM cache paths. Source the
workstation-local environment file or override it with `TERMEX_BUILD_ENV`:

```bash
source "${TERMEX_BUILD_ENV:-./build-env.sh}"
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

See the [runbook](docs/development/runbook.md) for the full build, test, and release
workflow.

## Repo map

- `Termex/App/` - app entry, gating, scene wiring
- `Termex/Core/` - SSH, security, storage, sync, diagnostics, transfer
- `Termex/Features/` - onboarding, terminal, servers, settings, keys, known hosts, paywall, snippets
- `Termex/UI/` - shared design system and common UI
- `TermexWidgets/` - Live Activity and widget extension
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

## Documentation

- [docs/index.md](docs/index.md) — documentation index.
- [AGENTS.md](./AGENTS.md) — agent guide.
- [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) — contribution workflow.
- [.github/SUPPORT.md](.github/SUPPORT.md) — support.
- [.github/SECURITY.md](.github/SECURITY.md) — vulnerability reporting.

Only connect to systems you own or are explicitly authorised to access. See the
[terms of use](https://magrathean.uk/solutions/termex/terms/) for the full conditions, including port
forwarding and proxying.

## Licence

Termex is licensed under the [MIT License](LICENSE). See [NOTICE](NOTICE) for third-party licences.

<sub>© 2026 MAGRATHEAN UK LTD · [Legal](https://github.com/magrathean-uk/.github/blob/main/LEGAL.md)</sub>
