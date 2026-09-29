# Runbook

Current release: `5.0` (`20`). Confirm both from Release build settings before archive or upload.

## Prerequisites

Use the local build environment before app build, app test, UI test, full-gate, or release work:

```bash
source "${TERMEX_BUILD_ENV:-./build-env.sh}"
```

The workstation-local file must provide `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE` and remain excluded from Git. Scripts fall back to `../build-env.sh` if the local file is absent. If neither file nor an explicit override exists, report the missing environment as a setup blocker.

For a different existing environment file, export `TERMEX_BUILD_ENV=/absolute/path/to/build-env.sh` before running scripts. `TERMEX_BUILD_ENV_PATH` remains a supported alias. Scripts require both cache paths and preserve the configured DerivedData path unless `TERMEX_XCODE_DERIVED_DATA_PATH` is explicitly set.

Run the build, test, install and release commands in this runbook through Clean Development (`clean-development run --session session-only -- <command>`), with the machine environment from `~/dev/env.zsh` left intact. Scripts under `scripts/` keep caches, derived data and fixtures under the routed variables (`XCODE_DERIVED_DATA_PATH`, `SWIFTPM_SHARED_CACHE`, `DEVDRIVE`) and never default into `~`. The MCP servers in `.vscode/mcp.json` start through `clean-development run` for the same reason. Run `dev-env-check` and `dev-audit` before finishing.

For iOS 27 verification, use Xcode 27 and set `TERMEX_UI_TEST_DESTINATION` to an installed iOS 27 simulator UUID (`platform=iOS Simulator,id=UUID`). Pass the same destination to manual `xcodebuild` commands; a device name alone can select an older installed runtime.

Use the shared schemes in `Termex.xcodeproj/xcshareddata/xcschemes/`:

- `Termex (Dev)` - Debug build, local app iteration, unit tests, UI tests, StoreKit config.
- `Termex (Release)` - Release build/archive checks; no testables are enabled in the scheme.

## Local lanes

```bash
source "${TERMEX_BUILD_ENV:-./build-env.sh}"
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

The full feature gate passes `--scratch-path` and `--cache-path` to every package `swift test`. They default to `$BOLYKI_DEV_LIBS/swiftpm-build/Termex/<package>` and `$BOLYKI_DEV_LIBS/swiftpm-cache` (the parent of `SWIFTPM_SHARED_CACHE` when `BOLYKI_DEV_LIBS` is unset); set `TERMEX_SWIFTPM_BUILD_ROOT` or `TERMEX_SWIFTPM_CACHE_PATH` to use other locations, and `TERMEX_SWIFTPM_JOBS` to change the job count (default `4`). The direct `swift test` commands above are routed by `tools.swift` in `.clean-development.json` when they run through Clean Development, which sends the SwiftPM shared cache to its managed cache root.

Set `TERMEX_UI_TEST_BATCH=1` to run non-live UI checks together and each VM's live checks together. Each test still resets app state, and UI tests run serially on the selected simulator. `TERMEX_UI_TEST_TIMEOUT_SECONDS` applies to the entire batch in this mode; use `3600` for the full matrix. The default keeps separate runner invocations per test.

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
- `TermexUITests/MarketingScreenshotTests.swift` writes current candidates under `artifacts/appstore-screens-v4/raw/<device-family>/`. Set `TERMEX_SCREENSHOT_DIR` on the `xcodebuild` command to select another output root. Treat those files as generated review artifacts; curate only approved release assets intentionally.

For local QEMU VM coverage, run preflight before live matrix or full gate:

```bash
TERMEX_VM_ROOT="${DEVDRIVE:-/Volumes/4TB/dev}/lab/termex-vms" \
TERMEX_VM_LIST="debian fedora alma opensuse" \
scripts/bootstrap_vm_fixtures.sh
```

Use `scripts/preflight_vm_fixtures.sh` when you only want validation without starting VMs. `TERMEX_VM_ROOT` defaults to `$DEVDRIVE/lab/termex-vms` (`/Volumes/4TB/dev/lab/termex-vms` when `DEVDRIVE` is unset); set it explicitly to reuse fixtures created elsewhere. The Colima and Docker state for these fixtures stays under the routed `COLIMA_HOME` and `DOCKER_CONFIG`: the generated `bin/start_vm.sh` exports both explicitly, reloads `~/dev/env.zsh` when a scrubbed environment dropped them, and stops instead of falling back to `~/.colima` or `~/.docker`. A fixture root created earlier keeps its old `start_vm.sh` until `scripts/create_colima_vm_fixtures.py --generate-only --root <root>` is run against it again.

Live SFTP coverage:

- `scripts/run_full_feature_gate.sh` is the authoritative command. It exports fixture env values and runs both VM-matrix SFTP tests and `LiveSFTPIntegrationTests`.
- Direct `swift test --package-path Packages/SSHCore --filter LiveSFTPIntegrationTests` can skip when live fixture env vars are not exported.

## Release

Use local credentials only. Set `TERMEX_ASC_KEY_PATH` to the local App Store Connect key under `~/dev/creds/` when it is not at the script’s default `~/dev/creds/apple/` location. Never commit the key.

```bash
./scripts/test_release_dispatch.sh
./scripts/test_release_dispatch.sh --full
./scripts/release_to_asc.sh --skip-upload
./scripts/release_to_asc.sh
```

The full dispatch check archives and exports locally without uploading or changing App Store metadata. `release_to_asc.sh --skip-upload` still syncs metadata; add `--skip-metadata-sync` for a completely local preflight.

The release script normalizes the embedded Mosh framework metadata before export signing and uses Apple’s system `rsync` during export. It validates bundle ID, marketing version, and build number before upload; manual packaging from the re-signed export payload is a fallback if Xcode export fails.

App Store text metadata for the current release lives in `marketing/app-store/v5.0/metadata/`. `scripts/release_to_asc.sh` resolves the marketing version from Xcode and syncs the matching `marketing/app-store/v<version>/metadata/` payload through the legacy `asc-cli` command interface before upload. The installed rorkai `asc` 5.4 CLI uses a different interface: use `--skip-metadata-sync` with the release script and sync metadata with its `localizations update` and `review details-update` commands after checking their help. Do not run the legacy metadata helper against that CLI. `scripts/sync_app_store_metadata.sh` no longer looks for `~/.local/bin/asc`: set `TERMEX_ASC_BIN` to a legacy `asc-cli` binary, or keep a checkout at `TERMEX_ASC_CLI_ROOT` (default `../asc-cli`).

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

## Known local blocker

An existing `build-env.sh` is required: use the local file, the sibling fallback, or `TERMEX_BUILD_ENV`. If none exists, app build/test/full-gate commands are blocked until local setup is restored.
