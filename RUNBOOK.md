# Runbook

## Local lanes

```bash
source ../build-env.sh
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
cd Packages/SSHCore && swift test
cd Packages/TerminalKit && swift test
./scripts/run_full_feature_gate.sh
```

Use `Termex (Dev)` for local iteration. The shared StoreKit config lives at `Termex/Resources/Products.storekit`.

When running manual `xcodebuild`, always include `-derivedDataPath "$XCODE_DERIVED_DATA_PATH"` and `-clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE"` from `build-env.sh`.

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
- `TermexUITests/MarketingScreenshotTests.swift` writes 9 App Store candidate screenshots to the UI test runner's `Desktop/TermexScreenshots/<device-family>/`. For v3, copy the final images into `marketing/app-store/v3.0.0/screenshots/`.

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

Use local credentials only. The shared App Store Connect key stays under `~/dev/creds/`.

```bash
./scripts/test_release_dispatch.sh
./scripts/test_release_dispatch.sh --full
./scripts/release_to_asc.sh --skip-upload
./scripts/release_to_asc.sh
```

The release script validates bundle id, marketing version, and build number before upload, then packages the IPA from the re-signed export payload on this Mac.

App Store text metadata for v3 lives in `docs/releases/v3.0.0-app-store.md`. Upload that text to the existing App Store version before attaching or submitting the build.

After Apple upload evidence exists, trigger the GitHub `Sentry Release` workflow manually with:

- `release_tag` (`vX.Y.Z`)
- `app_store_build` (numeric build number)
- `apple_release_evidence_url`
- `dsym_evidence_url`

## Guardrails

- Keep Keychain-backed secrets out of SwiftData and docs.
- Keep known-host validation on by default.
- Keep demo mode transport-free.
- If you change archive transfer, diagnostics, port forwarding, or tmux attach behavior, treat it as a cross-cutting change and verify the related package and UI lanes.
