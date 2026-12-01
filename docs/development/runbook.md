# Runbook

Confirm `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the Release build settings before archiving or uploading. Follow [Production autopilot](../../AGENTS.md#production-autopilot) for the approved release target.

## Prerequisites

Use the local build environment before app build, app test, UI test, full-gate, or release work:

```bash
export TERMEX_BUILD_ENV="${TERMEX_BUILD_ENV:-$HOME/dev/machine/bin/build-env.sh}"
source "$TERMEX_BUILD_ENV"
```

The shared workstation file provides `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE`. Git ignores a checkout-local `build-env.sh`.

For a different existing environment file, export `TERMEX_BUILD_ENV=/absolute/path/to/build-env.sh` before running scripts. `TERMEX_BUILD_ENV_PATH` remains a supported alias. Scripts require both cache paths and preserve the configured DerivedData path unless `TERMEX_XCODE_DERIVED_DATA_PATH` is explicitly set.

Use `hostload run --pool xcode` for Xcode and Swift build and test jobs, and check simulator admission before booting a test device. Keep the Clean Development environment from `~/dev/machine/env.zsh` so the cache, DerivedData and fixture paths stay routed. Verify placement with `clean-development layout --check`.

For iOS 27 verification, use Xcode 27 and set `TERMEX_UI_TEST_DESTINATION` to an installed iOS 27 simulator UUID (`platform=iOS Simulator,id=UUID`). Pass the same destination to manual `xcodebuild` commands; a device name alone can select an older installed runtime.

Use the shared schemes in `Termex.xcodeproj/xcshareddata/xcschemes/`:

- `Termex (Dev)` - Debug build, local app iteration, unit tests, UI tests, StoreKit config.
- `Termex (Release)` - Release build/archive checks; no testables are enabled in the scheme.

## Local lanes

```bash
source "$TERMEX_BUILD_ENV"
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination "$TERMEX_UI_TEST_DESTINATION" -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
cd Packages/SSHCore && swift test
cd Packages/TerminalKit && swift test
./scripts/run_full_feature_gate.sh
```

Use `Termex (Dev)` for local iteration. The shared StoreKit config lives at `Termex/Resources/Products.storekit`.

When running manual `xcodebuild`, always include `-derivedDataPath "$XCODE_DERIVED_DATA_PATH"` and `-clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE"` from `build-env.sh`.

Run app-level tests with:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination "$TERMEX_UI_TEST_DESTINATION" -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" test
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

## Purchase verification

The paywall sells the existing non-consumable `06` (Termex Full Access, US $9.99)
and the free non-consumable `com.magrathean.TermexApp.trial7days` (7-day Trial).
App Store Connect records: Full Access `6759594297` (metadata version 2) and
7-day Trial `6817857437` (metadata version 1), with en-GB/en-US localizations
and review screenshots. New trial and changed Full Access metadata require
Apple review before release.

The trial starts at the verified original StoreKit purchase date and expires after
seven days. Restore does not restart it. Both unlock every premium feature; the
free tier remains available after trial expiry. Legacy `03`/`04` subscriptions
are recognised while active and are not offered for new purchases.

Trial eligibility belongs to the purchasing Apple Account. Reinstalling or
clearing local app data does not erase the non-consumable transaction, and
restoring uses its original purchase date. This is not a one-trial-per-person
guarantee across different Apple Accounts. Expiry currently uses the device
clock; changing that clock can affect access. Do not describe the client-only
trial as tamper-proof or claim device/account abuse prevention. Stronger
enforcement requires a separate account and trusted server-time design.

Use `Products.storekit` for local purchase, cancellation, pending approval,
restore, refund and trial-expiry checks. Dev normally grants Pro locally; launch
with `-TERMEX_UI_TEST_FORCE_FREE` to exercise actual entitlements and
`-TERMEX_UI_TEST_OPEN_PAYWALL` to open the paywall. `PurchaseEntitlementTests`
covers date boundaries, restore dates, entitlement priority and revocation.
`StoreKitPurchaseTests` exercises the actual local StoreKit catalog, verified
purchases, refunds and trial refreshes, including an expired trial after the
local purchase cache and trial flag are deleted. `PaywallPurchaseUITests` checks the
displayed price, trial option, pinned purchase controls and dismissal. It also
taps both purchase buttons, checks access after relaunch with the local
entitlement cache cleared, and verifies that restore keeps the trial expiry.
If concurrent projects need different
package versions, pass `-clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE/Termex"`
to manual Xcode checks to isolate checkouts within the routed cache. Use
`-derivedDataPath "$XCODE_DERIVED_DATA_PATH/TermexPurchaseVerification"` for an
isolated verification build when other Xcode projects are running concurrently.

Run `TermexUITests/PaywallPurchaseUITests` first on a clean simulator. Its
automated setup launches and stops the app once to register the bundle before
configuring `SKTestSession`. Then run `TermexTests/StoreKitPurchaseTests` on the
same simulator, with the app still installed. `scripts/run_full_feature_gate.sh`
uses this order. Both lanes assert actual local StoreKit outcomes, including
verified Xcode transactions observed by the app and completion of restore.
An Apple Account sign-in or `Sandbox noAccount` in this local lane indicates
that setup failed. Save the result and fail the required lane.

Before release, verify both products in Apple sandbox on a device and attach
the trial and updated Full Access metadata to App Review with a build containing
this flow. Keep the annual product available until the replacement build and
trial are approved; existing subscribers can manage it from Settings.

## Live SSH UI

For the corrective release, run `scripts/check_ssh_peer.sh` for SSHCore and
`scripts/check_ssh_peer.sh --app` for the required saved-profile route check.
The app lane supplies two disposable loopback OpenSSH peers and validates the
stored host and port through the production known-host trust path. Both checks
fail if the required fixture or a named passing result is missing. The
general app lane excludes the dedicated live fixture class.

For disposable Debian and Fedora peers with real tmux, run `scripts/run_isolated_tmux_fixture.py` on an owned local Docker engine. Give each peer a free loopback port. On Colima, mount only the job's private temporary directory read-only at the same path and pin `DOCKER_HOST` to that profile's Unix socket. Run the fixture and its caller within a `hostload` heavy slot.

```bash
hostload run --pool heavy --label termex-tmux-fixture -- \
  scripts/run_isolated_tmux_fixture.py --port debian=2246 --port fedora=2247 -- \
  bash -c 'test -r "$TERMEX_VM_LOGIN_JSON"'
```

The wrapper verifies SSH authentication and tmux on both peers before calling the command, then removes the owned Docker resources and credentials. It prints an ownership journal path for recovery. If the job is killed and leaves that journal, run `scripts/run_isolated_tmux_fixture.py --recover JOURNAL` against the original local engine before removing the disposable profile.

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

Use `scripts/preflight_vm_fixtures.sh` when you only want validation without starting VMs. `TERMEX_VM_ROOT` defaults to `$DEVDRIVE/lab/termex-vms` (`/Volumes/4TB/dev/lab/termex-vms` when `DEVDRIVE` is unset); set it explicitly to reuse fixtures created elsewhere. The Colima and Docker state for these fixtures stays under the routed `COLIMA_HOME` and `DOCKER_CONFIG`: the generated `bin/start_vm.sh` exports both explicitly, reloads `~/dev/machine/env.zsh` when a scrubbed environment dropped them, and stops instead of falling back to `~/.colima` or `~/.docker`. A fixture root created earlier keeps its old `start_vm.sh` until `scripts/create_colima_vm_fixtures.py --generate-only --root <root>` is run against it again.

Live SFTP coverage:

- `scripts/run_full_feature_gate.sh` is the authoritative command. It exports fixture env values and runs both VM-matrix SFTP tests and `LiveSFTPIntegrationTests`.
- Direct `swift test --package-path Packages/SSHCore --filter LiveSFTPIntegrationTests` can skip when live fixture env vars are not exported.

## Release

The release script reads the App Store Connect key and its IDs from 1Password item `Personal / Apple App Store Connect Recovery Admin`. It writes a private temporary `AuthKey_<ID>.p8` for Xcode and altool, and removes that copy on exit. Unlock 1Password and enable its CLI integration before running. Set `TERMEX_ASC_1PASSWORD_ITEM` to another `op://vault/item` reference when needed. An explicit local-key override requires all three of `TERMEX_ASC_KEY_PATH`, `TERMEX_ASC_KEY_ID`, and `TERMEX_ASC_ISSUER_ID`. Never commit a key. Use the recovery signing identities and active profiles installed on this workstation; an archive created before certificate rotation must be rebuilt.

```bash
./scripts/test_release_dispatch.sh
./scripts/test_release_dispatch.sh --full
./scripts/release_to_asc.sh --skip-upload --skip-metadata-sync
```

The full dispatch check archives and exports locally without uploading or changing App Store metadata. `release_to_asc.sh --skip-upload` still syncs metadata; add `--skip-metadata-sync` for a completely local preflight.

The release script normalizes the embedded Mosh framework metadata before export signing and uses Apple’s system `rsync` during export. It validates bundle ID, marketing version, and build number before upload; manual packaging from the re-signed export payload is a fallback if Xcode export fails.

Use the App Store text in `marketing/app-store/v<version>/metadata/` for the version resolved from Xcode. The release script's metadata helper uses the legacy `asc-cli` interface. With the installed `asc` CLI, use `--skip-metadata-sync` for the archive and apply the copy with `asc localizations update` and `asc review details-update` as described in [Production autopilot](../../AGENTS.md#production-autopilot).

## Guardrails

- Keep Keychain-backed secrets out of SwiftData and docs.
- Keep known-host validation on by default.
- Keep demo mode transport-free. Demo sessions run against the on-device demo server in `Termex/Features/Demo/` (sandbox filesystem under Application Support, simulated shell, SFTP and transfer backends, loopback-only forward preview). App Review relies on it to reach every feature, so extend it when a new feature needs a server.
- If you change archive transfer, diagnostics, port forwarding, or tmux attach behavior, treat it as a cross-cutting change and verify the related package and UI lanes.
- Do not commit `/tmp/termex-ui-test-config.plist`, VM login material, App Store Connect keys, `.derived-data/`, `DerivedData/`, `.build/`, `.swiftpm/`, `artifacts/`, archives, or generated screenshots.
- Treat vendored `Packages/SwiftTerm` and `Packages/swift-nio-ssh` as source in this repo. Update them only when the task explicitly needs vendored code changes.
- The SSH fork is based on Joannis `swift-nio-ssh` 0.3.5 at `791437a67f5394b13060314c778c0f63124803b1`. Eleven restored upstream `Tests/NIOSSHTests` files match their Git blob IDs. Seven carry changes for the fork’s parser roles, version rules, expanded authentication responses, packet limits, scaled flow-control window and removal of embedded private-key fixtures. Certificate authentication tests generate ephemeral signing keys in memory, while public certificate parser vectors remain. The unused example server rejects `.authAgent` channels explicitly. `AgentForwardingWireTests.swift` is Termex coverage for its agent request delta. The Termex maintainer owns the fork, the standalone `swift test --package-path Packages/swift-nio-ssh -j 4` lane, and the independent OpenSSH peer gate.

## Done when

- The smallest relevant build/test/release lane has run, or the exact missing local prerequisite is listed.
- Transport, terminal, SFTP, known-host, tmux, and port-forwarding changes include `Packages/SSHCore` and `Packages/TerminalKit` tests unless blocked.
- Live SSH or VM-matrix work records fixture host requirements and keeps generated plist/login data local.
- Release work records `scripts/test_release_dispatch.sh` result before upload.
- Documentation is updated when commands, setup, generated artifacts, or release flow change.

## Known local blocker

If the shared build environment is unavailable, point `TERMEX_BUILD_ENV` at an existing file that provides the two cache paths before running builds or tests.
