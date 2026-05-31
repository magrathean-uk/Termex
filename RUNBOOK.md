# Runbook

## Prerequisites

Use the local build environment before app build, app test, UI test, full-gate, or release work:

```bash
source /Users/bolyki/dev/source/build-env.sh
```

The repo docs and scripts expect it to provide `XCODE_DERIVED_DATA_PATH`, `SWIFTPM_SHARED_CACHE`, and local machine paths. If the file is missing, do not create a replacement in this repo. Report the missing shared env file as a local setup blocker.

Use the shared schemes in `Termex.xcodeproj/xcshareddata/xcschemes/`:

- `Termex (Dev)` - Debug build, local app iteration, unit tests, UI tests, StoreKit config.
- `Termex (Release)` - Release build/archive checks; no testables are enabled in the scheme.

## Local lanes

```bash
source /Users/bolyki/dev/source/build-env.sh
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
cd Packages/SSHCore && swift test
cd Packages/TerminalKit && swift test
./scripts/run_full_feature_gate.sh
```

Use `Termex (Dev)` for local iteration. The shared StoreKit config lives at `Termex/Resources/Products.storekit`.

When running manual `xcodebuild`, always include `-derivedDataPath "$XCODE_DERIVED_DATA_PATH"` and `-clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE"` from `build-env.sh`.

Run app-level tests with:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" test
```

Run package tests directly when the change is local to a package:

```bash
cd Packages/AgentKit && swift test
cd Packages/ConfigKit && swift test
cd Packages/SSHCore && swift test
cd Packages/TerminalKit && swift test
```

There is no repo-level SwiftLint, SwiftFormat, or standalone typecheck command in this checkout. Use the build and test lanes as the compile/typecheck gate.

## Live SSH UI

Prepare one or two real VMs before running live UI coverage:

```bash
TERMEX_TEST_TARGET_HOST=HOST \
TERMEX_TEST_PROVISION_USER=USER \
bash scripts/prepare_live_ssh_ui_fixture.sh
```

Add `TERMEX_TEST_JUMP_HOST=HOST` when the jump-host path matters. The prep script writes `/tmp/termex-ui-test-config.plist`.

Run live suites with:

```bash
TERMEX_UI_TEST_SET=smoke bash scripts/run_live_ui_tests.sh
TERMEX_UI_TEST_SET=full bash scripts/run_live_ui_tests.sh
```

- `smoke` covers key auth, password auth, bad password, and theme picker.
- `full` adds slow trust, tmux, relaunch restore, certificate auth, jump host, and port forwarding.
- `TermexUITests/MarketingScreenshotTests.swift` writes 9 App Store candidate screenshots to the UI test runner's `Desktop/TermexScreenshots/<device-family>/`. For v3.1, copy the final images into `marketing/app-store/v3.1.0/screenshots/`.

For local QEMU VM coverage, run preflight before live matrix or full gate:

```bash
TERMEX_VM_ROOT=/Users/bolyki/dev/test/termex-vms \
TERMEX_VM_LIST="debian fedora alma opensuse" \
scripts/bootstrap_vm_fixtures.sh
```

Use `scripts/preflight_vm_fixtures.sh` when you only want validation without starting VMs.

Live SFTP coverage:

- `scripts/run_full_feature_gate.sh` is the authoritative command. It exports fixture env values and runs both VM-matrix SFTP tests and `LiveSFTPIntegrationTests`.
- Direct `swift test --package-path Packages/SSHCore --filter LiveSFTPIntegrationTests` can skip when live fixture env vars are not exported.

## Release

Use local credentials only. The shared App Store Connect key stays under `~/dev/creds/apple/`.

```bash
./scripts/test_release_dispatch.sh
./scripts/test_release_dispatch.sh --full
./scripts/release_to_asc.sh --skip-upload
./scripts/release_to_asc.sh
```

The release script validates bundle id, marketing version, and build number before upload, then packages the IPA from the re-signed export payload on this Mac.

App Store text metadata for the current release lives in `docs/releases/v3.1.0-app-store.md`. `scripts/release_to_asc.sh` now syncs the matching `marketing/app-store/v<version>/metadata/` payload through `asc-cli` before upload.

## Guardrails

- Keep Keychain-backed secrets out of SwiftData and docs.
- Keep known-host validation on by default.
- Keep demo mode transport-free.
- If you change archive transfer, diagnostics, port forwarding, or tmux attach behavior, treat it as a cross-cutting change and verify the related package and UI lanes.
- Do not commit `/tmp/termex-ui-test-config.plist`, VM login material, App Store Connect keys, `.derived-data/`, `DerivedData/`, `.build/`, `.swiftpm/`, `artifacts/`, archives, or generated screenshots.
- Treat vendored `Packages/SwiftTerm` and `Packages/swift-nio-ssh` as source in this repo. Update them only when the task explicitly needs vendored code changes.

## Done when

- The smallest relevant build/test/release lane has run, or the exact missing local prerequisite is listed.
- Transport, terminal, SFTP, known-host, tmux, and port-forwarding changes include `Packages/SSHCore` and `Packages/TerminalKit` tests unless blocked.
- Live SSH or VM-matrix work records fixture host requirements and keeps generated plist/login data local.
- Release work records `scripts/test_release_dispatch.sh` result before upload.
- Documentation is updated when commands, setup, generated artifacts, or release flow change.

## Known local blockers

- `/Users/bolyki/dev/source/build-env.sh` is required by docs and several scripts. If absent, app build/test/full-gate commands should be reported blocked until local setup is restored.
- Root-level `/Users/bolyki/dev/source/AGENTS.md` and `/Users/bolyki/dev/source/AGENT_INDEX.md` are optional shared guides. If absent, continue with repo-local `AGENTS.md`, `README.md`, and this runbook.
