# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Stack

Swift 6 / SwiftUI iOS app, strict concurrency on. Local SwiftPM packages, no XcodeGen. Two app schemes: `Termex (Dev)` for local iteration and `Termex (Release)`. App and all local packages target iOS 26+ (swift-tools 6.2); vendored SwiftTerm/swift-nio-ssh keep their lower floors.

## Build & test

Always source `/Users/bolyki/dev/source/build-env.sh` first — it exports `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE`, which manual `xcodebuild` invocations must pass through. If that file is missing, report it as a local setup blocker; do not create a replacement in this repo. Per RUNBOOK, local iteration uses `Termex (Dev)` on iPhone 17 Pro:

```bash
source /Users/bolyki/dev/source/build-env.sh

# App build
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build

# Package tests (faster than xcodebuild for SPM-only changes)
cd Packages/SSHCore && swift test       # also: TerminalKit, ConfigKit, AgentKit

# App-level test bundle
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# Authoritative pre-merge gate (runs VM-matrix SFTP + LiveSFTPIntegrationTests)
./scripts/run_full_feature_gate.sh
```

Single-test filter: append `-only-testing:SSHCoreTests/SFTPProtocolTests/testFoo` (xcodebuild) or `--filter SFTPProtocolTests.testFoo` (swift test).

There is no SwiftLint, SwiftFormat, or standalone typecheck command — build and tests are the compile/typecheck gate.

## Live SSH / UI fixtures

Live UI suites need real VMs. `scripts/prepare_live_ssh_ui_fixture.sh` writes `/tmp/termex-ui-test-config.plist`; `scripts/run_live_ui_tests.sh` runs `smoke` (key/password auth, theme picker) or `full` (adds tmux, relaunch restore, certs, jump host, port forwarding). Local QEMU matrix uses `scripts/bootstrap_vm_fixtures.sh` / `preflight_vm_fixtures.sh`. None of these fixtures or the plist may be committed.

Beware: running `LiveSFTPIntegrationTests` directly via `swift test --filter` silently skips when the live fixture env vars are not exported — the full feature gate exports them for you.

## Repository layout

- `Termex/App/` — app entry, gating, scene wiring
- `Termex/Core/{SSH,Security,Storage,Sync,Models,Diagnostics,Transfer,Tailnet,Activity,Settings}/` — SSH stack, secret storage, SwiftData models, sync, diagnostics, SFTP transfer, etc.
- `Termex/Features/{Onboarding,Terminal,Servers,Keys,KnownHosts,Settings,Paywall,Snippets,Transfers}/` — SwiftUI feature surfaces
- `Termex/Shared/`, `Termex/UI/DesignSystem/` — shared utilities and design system
- `Termex/Resources/Products.storekit` — checked-in StoreKit config
- `Packages/SSHCore` — SSH transport (depends on swift-nio-ssh + swift-crypto + AgentKit)
- `Packages/TerminalKit` — terminal emulation (wraps SwiftTerm on Apple platforms)
- `Packages/{AgentKit,ConfigKit,MoshCore}` — auth-agent, ssh_config parsing, mosh experiments
- `Packages/{SwiftTerm,swift-nio-ssh}` — vendored upstream forks; treat as source of truth, do not regenerate from upstream casually
- `TermexTests/`, `TermexUITests/` — unit/integration and UI/marketing flows
- `TermexWidgets/` — widget extension
- `scripts/` — fixture, gate, and release helpers

## Runtime shape

`TermexApp` boots SwiftData + secure storage + sync mode + crypto + the shared SSH client. `ContentGate` routes onboarding / paywall / main shell. `RootView` restores last route. `TerminalScreen` + `TerminalSessionViewModel` resolve auth, attach tmux, set up forwards, then open the shell. `KnownHostsPromptCoordinator` serializes trust prompts; `KnownHostsStore` enforces trust at the SSH layer. `DiagnosticsArchiveBuilder` and `TermexArchiveTransfer` package support/migration data.

## Invariants

- Strict-concurrency assumptions, known-host enforcement, and tmux resume behavior are load-bearing — preserve them.
- Secrets stay in Keychain; syncable metadata is separate from device-local secrets.
- No Sentry or external crash telemetry. Diagnostics stay local unless RUNBOOK says otherwise.
- Demo mode must remain transport-free.
- Cross-cutting changes (archive transfer, diagnostics, port forwarding, tmux attach) require running both package tests and the relevant UI lanes.
- Run `Packages/SSHCore` and `Packages/TerminalKit` tests when touching transport, terminal, SFTP, known-host, tmux, or port-forwarding code.
- If the worktree is dirty, assume user changes are intentional and work on top of the newest state.

## Release

Local credentials only; App Store Connect key lives at `~/dev/creds/apple/`. Use `scripts/test_release_dispatch.sh` (`--full` for the full path) and `scripts/release_to_asc.sh` (`--skip-upload` to dry-run). Current App Store text lives in `docs/releases/v3.1.0-app-store.md` and syncs from `marketing/app-store/v3.1.0/metadata/`.

## Canonical docs

[AGENTS.md](./AGENTS.md), [README.md](./README.md), [RUNBOOK.md](./RUNBOOK.md), [docs/file-transfer.md](./docs/file-transfer.md).
