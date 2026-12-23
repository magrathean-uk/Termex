# Runbook

This page covers setup, tests, live checks and releases. The short list of everyday commands is in [AGENTS.md](../../AGENTS.md#build-and-test).

## Prerequisites

Use Xcode 27 and an installed iOS simulator. List the simulators with `xcrun simctl list devices available`, and pass one by its identifier (`platform=iOS Simulator,id=UUID`). A device name alone can select an older installed runtime.

The scripts in `scripts/` read two paths from an environment file, so that build output stays outside the checkout. Create `build-env.sh` in the repository root, which Git ignores:

```bash
export XCODE_DERIVED_DATA_PATH="$HOME/Library/Caches/termex/DerivedData"
export SWIFTPM_SHARED_CACHE="$HOME/Library/Caches/termex/SourcePackages"
```

To keep the file somewhere else, export `TERMEX_BUILD_ENV=/absolute/path/to/build-env.sh`. `TERMEX_BUILD_ENV_PATH` is an accepted alias. The scripts stop when either path is missing. `TERMEX_XCODE_DERIVED_DATA_PATH` overrides the DerivedData path for one run. `scripts/check_ssh_peer.sh` is an exception: it does not look for the file in the checkout or read the alias. See [Live SSH tests](#live-ssh-tests) for its setup.

For the commands on this page, load the file and choose the simulator once per shell:

```bash
source ./build-env.sh
export TERMEX_UI_TEST_DESTINATION='platform=iOS Simulator,id=SIMULATOR_UDID'
```

The shared schemes are in `Termex.xcodeproj/xcshareddata/xcschemes/`:

- `Termex (Dev)`: Debug build, unit tests and interface tests.
- `Termex (Release)`: Release build and archive. It runs no tests.

## Package tests

Run these from the repository root. They need no simulator:

```bash
swift test --package-path Packages/AgentKit --force-resolved-versions
swift test --package-path Packages/ConfigKit --force-resolved-versions
swift test --package-path Packages/SSHCore --force-resolved-versions
swift test --package-path Packages/TerminalKit --force-resolved-versions
swift test --package-path Packages/SSHHybridKEX
swift test --package-path Packages/swift-nio-ssh -j 4
```

ConfigKit, AgentKit, TerminalKit and swift-nio-ssh also build and pass on Linux. SSHCore does not build there. SSHHybridKEX builds on Linux, but its tests need CryptoKit and none of them run.

## App build and tests

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination "$TERMEX_UI_TEST_DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination "$TERMEX_UI_TEST_DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -parallel-testing-enabled NO \
  -only-testing:TermexTests -skip-testing:TermexTests/SavedSSHOpenSSHPeerTests test
```

`SavedSSHOpenSSHPeerTests` fails without two local OpenSSH servers. `scripts/check_ssh_peer.sh --app` starts them and runs it. Do not run `test` without `-only-testing`: the scheme also contains the live interface tests and the screenshot tests.

There is no SwiftLint, SwiftFormat or separate type check. The build and the tests are the static check.

## Full feature gate

`scripts/run_full_feature_gate.sh` runs the package tests, the app tests, the interface tests and the live tests on virtual machines. It needs the environment file and the prepared machines below.

- `TERMEX_SWIFTPM_BUILD_ROOT` and `TERMEX_SWIFTPM_CACHE_PATH` set the SwiftPM folders. The defaults are next to `SWIFTPM_SHARED_CACHE`. `TERMEX_SWIFTPM_JOBS` sets the number of jobs (4 by default).
- `TERMEX_UI_TEST_BATCH=1` runs the interface tests that need no server in one batch, and each machine's live tests in another. `TERMEX_UI_TEST_TIMEOUT_SECONDS` then applies to the whole batch: use 3600 for the full matrix.

## Free features

Termex has no in-app purchase, subscription or purchase screen. `TermexTests/UnlimitedServerCreationTests` checks that saving and importing many servers succeeds. On a clean simulator, Add Server, Remote Files, Port Forwards and Snippets open without a purchase prompt.

## Live SSH tests

These tests connect to real servers. Use machines that you own and can throw away.

`scripts/check_ssh_peer.sh` tests SSHCore against two local OpenSSH servers, and `--app` tests the saved-server route in the app. Both stop with an error when a server or a named result is missing.

Both need the `hostload` command on `PATH`; it is not part of this repository, and the script stops without it. They also need `TERMEX_BUILD_ENV`, because the default is a workstation file outside the checkout, and `CLEAN_DEV_BUILDS`, a folder for build output that the `build-env.sh` above does not set. From the repository root:

```bash
export CLEAN_DEV_BUILDS="$HOME/Library/Caches/termex/builds"
TERMEX_BUILD_ENV="$PWD/build-env.sh" scripts/check_ssh_peer.sh
TERMEX_BUILD_ENV="$PWD/build-env.sh" scripts/check_ssh_peer.sh --app
```

`scripts/run_isolated_tmux_fixture.py` starts Debian and Fedora containers with tmux on a local Docker engine. Give each a free port on the loopback address:

```bash
scripts/run_isolated_tmux_fixture.py --port debian=2246 --port fedora=2247 -- \
  bash -c 'test -r "$TERMEX_VM_LOGIN_JSON"'
```

It checks SSH login and tmux on both before it calls your command, and it removes its containers and credentials afterwards. It prints the path of a journal. If the job is killed, run `scripts/run_isolated_tmux_fixture.py --recover JOURNAL` against the same engine. On Colima, mount only the job's temporary folder, read-only and at the same path, and set `DOCKER_HOST` to that profile's socket.

`scripts/prepare_live_ssh_ui_fixture.sh` prepares a server for the live interface tests. It creates users, trusts a certificate authority and switches on password login on the target, and it has no undo. Use it only on a machine you will delete:

```bash
TERMEX_TEST_TARGET_HOST=HOST TERMEX_TEST_PROVISION_USER=USER bash scripts/prepare_live_ssh_ui_fixture.sh
```

Add `TERMEX_TEST_JUMP_HOST=HOST` to test the jump host path. The script writes `/tmp/termex-ui-test-config.plist`, and the live tests are skipped without that file. Then run one of the two sets:

```bash
TERMEX_UI_TEST_SET=smoke bash scripts/run_live_ui_tests.sh
```

```bash
TERMEX_UI_TEST_SET=full bash scripts/run_live_ui_tests.sh
```

- `smoke` covers key login, password login, a wrong password and the theme picker.
- `full` adds slow trust, tmux, restoring after a relaunch, certificate login, the jump host and port forwarding.

The script succeeds even when every live test was skipped, so read the result for skipped tests.

For the virtual machine matrix, name the folder that holds the machines:

```bash
TERMEX_VM_ROOT=/absolute/path/to/termex-vms TERMEX_VM_LIST="debian fedora alma opensuse" \
  scripts/bootstrap_vm_fixtures.sh
```

`scripts/preflight_vm_fixtures.sh` checks the machines without starting them. The machines keep their Colima and Docker state in `COLIMA_HOME` and `DOCKER_CONFIG`, which must be set.

The live file transfer tests run as part of the full gate. `swift test --package-path Packages/SSHCore --filter LiveSFTPIntegrationTests` skips them when the server settings are not exported.

## Screenshots

`scripts/capture_asc_screenshots.sh` makes the App Store screenshots from demo data. `testMarketingScreenshots` in `TermexUITests/MarketingScreenshotTests.swift` makes review pictures of the setup screens. It is skipped unless you name an output folder, and it empties that folder first. Xcode passes a variable to the test only with the `TEST_RUNNER_` prefix:

```bash
TEST_RUNNER_TERMEX_SCREENSHOT_DIR=/absolute/path/to/new-folder xcodebuild \
  -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination "$TERMEX_UI_TEST_DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -only-testing:TermexUITests/MarketingScreenshotTests/testMarketingScreenshots test
```

## Release

A release needs the owner's approval for the exact version and build. Nothing on this page grants it.

`scripts/release_to_asc.sh` reads the App Store Connect key from the 1Password item named in `TERMEX_ASC_1PASSWORD_ITEM` (`op://vault/item`), or from a local file when `TERMEX_ASC_KEY_PATH`, `TERMEX_ASC_KEY_ID` and `TERMEX_ASC_ISSUER_ID` are all set. It writes a private temporary copy of the key and removes it on exit. Never commit a key.

1. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the Xcode project, update `CHANGELOG.md`, and commit. The script does not check that the working folder is clean, so check it yourself and note the commit.
2. Run the package tests, the app tests and the live checks that cover the changes.
3. Run `scripts/test_release_dispatch.sh`. With `--full` it also archives and exports, without an upload. It expects the store text in `marketing/app-store/v<version>/metadata/`.
4. Archive and export without touching the store. Name the output files, because the script deletes unnamed ones when it ends, together with the crash symbols:

   ```bash
   scripts/release_to_asc.sh --skip-upload --skip-metadata-sync \
     --archive-path /absolute/path/Termex.xcarchive --export-path /absolute/path/export \
     --ipa-path /absolute/path/Termex.ipa
   ```

   `--skip-upload` alone still changes the store listing.
5. Upload that file, and wait until App Store Connect reports the build as `VALID`:

   ```bash
   asc builds upload --app "$APP_ID" --platform IOS --ipa "$IPA" --version "$VERSION" --build-number "$BUILD" --checksum
   ```

6. Create the store version if it does not exist, apply the text with `asc localizations update` and `asc review details-update`, and attach the build with `asc versions attach-build`.
7. Run `asc validate`. Submit with `asc review submit` only when it reports no blocking problem.
8. Read the version and the submission back with `asc versions view` and `asc review submissions-get`. After the release, check the public listing.

A faulty submission can be withdrawn with `asc review submissions-cancel` before it is released. After that, the way back is a new build with a higher number.

The script also normalises the metadata of the embedded Mosh framework before signing, uses Apple's `rsync` for the export, and checks the bundle identifier, version and build number of the exported app.

## Vendored code

`Packages/SwiftTerm` and `Packages/swift-nio-ssh` are maintained in this repository. Change them only when the task needs it.

The SSH fork is based on Joannis `swift-nio-ssh` 0.3.5 at `791437a67f5394b13060314c778c0f63124803b1`. Its tests in `Tests/NIOSSHTests` come from upstream. Some carry changes for the fork's parser roles, version rules, authentication responses, packet limits and flow-control window. Certificate tests create their signing keys in memory. `AgentForwardingWireTests.swift` covers Termex's own agent request. After a change to the fork, run its tests and `scripts/check_ssh_peer.sh`.

## Files that stay out of Git

Do not commit `/tmp/termex-ui-test-config.plist`, login files of test machines, App Store Connect keys, build output, `artifacts/`, archives or generated screenshots.
