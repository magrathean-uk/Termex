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
swift test --package-path Packages/ConfigKit
swift test --package-path Packages/SSHCore --force-resolved-versions
swift test --package-path Packages/TerminalKit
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

### Which tests a change needs

Run the row that fits, not the whole set. A small change to text, colour or layout needs the build and a look at the screen, no test class. Add `-only-testing:TermexTests/CLASS` for each class. The whole of `TermexTests` is for a release, a change to shared models, or a change that fits no row.

| Changed | Run |
| --- | --- |
| `Packages/NAME` | `swift test --package-path Packages/NAME`, and `--filter CLASS` while you work |
| `Packages/swift-nio-ssh`, `SSHHybridKEX` or `AgentKit` | its own tests, then SSHCore |
| `Packages/SwiftTerm` | `swift test --package-path Packages/SwiftTerm`, then TerminalKit |
| `Termex/Features/Terminal`: input, paste, extra keys | `TerminalInputTransformerTests`, `TerminalInputSessionTests`, `TerminalPasteProductionPathTests`, `ExtraKeyLayoutTests` |
| `Termex/Features/Terminal`: sessions, reconnect, tmux | `TerminalSessionEngineLifecycleTests`, `RuntimeReliabilityTests`, `SessionStoreTests`, `TmuxAttachMonitorTests` |
| `Termex/Features/Terminal`: forwards | `ForwardPresentationTests`, `DemoForwardTests`, `TerminalSessionEngineLifecycleTests` |
| `Termex/Features/Terminal`: panes, focus, windows | `WorkspaceLayoutPlanTests`, `WorkspaceFocusRequestTests`, `WorkspaceFocusResponderTests`, `TerminalSceneOwnershipTests`, `WorkplaceRestoreTests` |
| `Termex/Core/Transfer/SFTP`, `Termex/Features/Transfers` | `TransferEngineTests`, `LiveTransferBackendTests`, `OverwritePromptQueueTests`, `RemoteFileBrowserListingTests`, `RemoteFileBrowserSafetyTests`, and the class named after the file |
| `Termex/Core/SSH`: host keys | `KnownHostsTrustTests`, `HostVerificationPresentationTests`, `SSHFPResolverTests`, `SSHTrustAndConfigImportTests` |
| `Termex/Core/SSH`: login route, keys, `ssh_config` | `ConnectionResolverAgentForwardingTests`, `ConnectionResolverConfigTests`, `SSHConfigImportTests`, `SSHTrustAndConfigImportTests`, `ArchitectureDeepeningTests` |
| `Termex/Core/Models`, `Core/Storage`, `Core/Sync` | `StoreUpgradeTests`, `SecureStoreSaveSafetyTests`, `SecureStoreLegacyMigrationTests`, `ArchitectureDeepeningTests`, `KeyRepairTests`, and the classes in `AppDataMaintenanceSyncTests.swift` |
| `TermexArchiveTransfer.swift`, `ImportPlan.swift` | `ArchiveImportSafetyTests`, `ArchiveImportLifecycleTests`, `ArchiveRoundTripTests`, `ImportPlanTests` |
| `Termex/Core/Diagnostics` | `DiagnosticsRedactorTests`, `DiagnosticsDeletionTests` |
| `Termex/Features/Demo` | the four `Demo...Tests` classes that fit, `LocalTerminalSessionTests` |
| `Termex/Features/Servers`, `Onboarding`, `Snippets`, `Settings` | the class named after the file, such as `ServerFormSupportTests` or `QuickConnectParserTests` |
| `scripts/` | the test beside the script |

After a change to a script in `scripts/`, run the test beside it. They use stand-ins and reach no server or store: `test_ui_test_scripts.py`, `test_vm_fixture_generation.py`, `test_isolated_tmux_fixture.py`, `test_app_store_metadata.py` and `test_release_paths.sh`. The last one needs macOS.

## Code scanning

`.github/workflows/codeql.yml` scans every pull request, `main` and once a week. On a pull request, the Swift part is skipped when every changed file is on the list of paths in the `changes` job, such as `docs/` and `scripts/`. Take a path off that list when the app build starts to read it. The Swift part runs on GitHub's `xcode-27` machines and builds the app with the Xcode that `DEVELOPER_DIR` names there; raise that path when the project needs a newer one. It builds without `sandbox-exec` and leaves out the Metal shaders, because the scanner can start neither the sandbox nor the Metal compiler. GitHub's own setup of the code scanning stays switched off in the repository settings: it runs an older Xcode, and GitHub refuses the results of this file while it is on.

## Full feature gate

`scripts/run_full_feature_gate.sh` runs the tests of all six packages above, the app tests, the interface tests and the live tests on virtual machines. It needs the environment file and the prepared machines below.

- `TERMEX_SWIFTPM_BUILD_ROOT` and `TERMEX_SWIFTPM_CACHE_PATH` set the SwiftPM folders. The defaults are next to `SWIFTPM_SHARED_CACHE`. `TERMEX_SWIFTPM_JOBS` sets the number of jobs (4 by default).
- The gate runs every interface test that is not in a list in `scripts/ui_test_common.sh`, so a new test is covered by default. It stops when a test skips itself without a server and is in no list.
- A simulator that does not start the test runner, and a run that reaches the time limit, are tried again. On the virtual machines a failed test also gets a second try. The gate ends with a list of everything that needed another try. For a release, set `TERMEX_UI_TEST_STRICT=1`: a failed test is not repeated, and any other repeat fails the gate.
- `TERMEX_UI_TEST_BATCH=1` runs the interface tests that need no server in one batch, and each machine's live tests in another. `TERMEX_UI_TEST_TIMEOUT_SECONDS` then applies to the whole batch: use 3600 for the full matrix.

## Free features

Termex has no in-app purchase, subscription or purchase screen. `TermexTests/UnlimitedServerCreationTests` checks that saving and importing many servers succeeds. On a clean simulator, Add Server, Remote Files, Port Forwards and Snippets open without a purchase prompt.

## Live SSH tests

These tests connect to real servers. Use machines that you own and can throw away.

`scripts/check_ssh_peer.sh` tests SSHCore against two local OpenSSH servers, and `--app` tests the saved-server route in the app. Both stop with an error when a server or a named result is missing. `--app` creates an iPhone 17 Pro on the newest installed iOS runtime; `TERMEX_PEER_SIM_RUNTIME` and `TERMEX_PEER_SIM_DEVICE_TYPE` choose another one by its `simctl` identifier.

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

`scripts/prepare_live_ssh_ui_fixture.sh` prepares a server for the live interface tests. It creates users, trusts a certificate authority and switches on password login on the target. Use it only on a machine you can throw away:

```bash
TERMEX_TEST_TARGET_HOST=HOST TERMEX_TEST_PROVISION_USER=USER bash scripts/prepare_live_ssh_ui_fixture.sh
```

Add `TERMEX_TEST_JUMP_HOST=HOST` to test the jump host path. The script writes the login data to `/tmp/termex-ui-test-config.plist`, where the live tests read it. Exported `TERMEX_UI_TEST_...` variables come first. Then run one of the two sets:

```bash
TERMEX_UI_TEST_SET=smoke bash scripts/run_live_ui_tests.sh
```

```bash
TERMEX_UI_TEST_SET=full bash scripts/run_live_ui_tests.sh
```

- `smoke` covers key login, password login, a wrong password and the theme picker.
- `full` adds slow trust, tmux, restoring after a relaunch, certificate login, the jump host and port forwarding.

The script stops before the build when a setting is missing, and fails when a requested test was skipped. Without `TERMEX_UI_TEST_JUMP_HOST` it says so and leaves out the jump host test.

To undo the preparation, run it again with the same variables and `--remove`. It deletes the accounts that it created, its certificate authority and its SSH server file, and the local login data:

```bash
TERMEX_TEST_TARGET_HOST=HOST TERMEX_TEST_PROVISION_USER=USER bash scripts/prepare_live_ssh_ui_fixture.sh --remove
```

For the virtual machine matrix, name the folder that holds the machines:

```bash
TERMEX_VM_ROOT=/absolute/path/to/termex-vms TERMEX_VM_LIST="debian fedora alma opensuse" \
  scripts/bootstrap_vm_fixtures.sh
```

`scripts/preflight_vm_fixtures.sh` checks the machines without starting them. The machines keep their Colima and Docker state in `COLIMA_HOME` and `DOCKER_CONFIG`, which must be set. If preflight reports outdated generated assets, regenerate the affected fixtures with the generator's `--generate-only` and `--vm-list` flags. Shared fixture repair preserves the other machines' logins. Existing Docker images and containers with an outdated generation are kept for you to review and refresh in the routed Docker environment.

The full gate uses the same login matrix for UI and live file transfer tests. Set `TERMEX_VM_LOGIN_JSON` to use a file other than `login.json` under `TERMEX_VM_ROOT`. The VM UI runner passes each machine's settings directly to Xcode and leaves the standalone live UI fixture file intact.

`swift test --package-path Packages/SSHCore --force-resolved-versions --filter LiveSFTPIntegrationTests` skips live file transfer tests when the server settings are not exported.

## Screenshots

`scripts/capture_asc_screenshots.sh` makes the App Store screenshots from demo data. The present set is in `marketing/app-store/screenshots/`; a new one replaces it. Keep new preview videos out of Git, because each version stays in the history for good.

Before the next store update, take the iPad pictures again. In the set taken for 2027.1.0, `marketing/app-store/screenshots/iPad13/03-tmux-session-resume.png` shows a "UI Testing" heading in the list behind the Edit Server sheet. The capture tests hide that section now. Run `scripts/capture_asc_screenshots.sh --device <iPad simulator UDID> --out <raw dir>`, frame the set as [the screenshot notes](../../marketing/app-store/screenshots/README.md) describe, and check all iPad pictures in the store listing after the upload.

`testMarketingScreenshots` in `TermexUITests/MarketingScreenshotTests.swift` makes review pictures of the setup screens. It is skipped unless you name an output folder, and it empties that folder first. Xcode passes a variable to the test only with the `TEST_RUNNER_` prefix:

```bash
TEST_RUNNER_TERMEX_SCREENSHOT_DIR=/absolute/path/to/new-folder xcodebuild \
  -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination "$TERMEX_UI_TEST_DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -only-testing:TermexUITests/MarketingScreenshotTests/testMarketingScreenshots test
```

## Release

A release needs the owner's approval for the exact version and build. Nothing on this page grants it.

`scripts/release_to_asc.sh` reads the App Store Connect key from the 1Password item named in `TERMEX_ASC_1PASSWORD_ITEM` (`op://vault/item`), or from a local file when `TERMEX_ASC_KEY_PATH`, `TERMEX_ASC_KEY_ID` and `TERMEX_ASC_ISSUER_ID` are all set. It has no default item. Use a key that can upload builds and edit the listing, not an account administrator's key. The script writes a private temporary copy of the key and removes it on exit. Never commit a key.

If releases are still made with an administrator's key, create that smaller key in App Store Connect before the next release, put it in the item that `TERMEX_ASC_1PASSWORD_ITEM` names, and use it from then on.

1. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the Xcode project, update `CHANGELOG.md`, and commit. An upload needs a clean working folder and a commit that is on the remote `main` branch.
2. Run the package tests, the app tests, the live checks that cover the changes, and `scripts/check_third_party_versions.py`. If a synced SwiftData model has changed since the last release, the production schema in CloudKit needs the same change, or the new fields never sync. Run a development build with sync on so that the development schema has them. Then, with the owner's approval, use Deploy Schema Changes in the CloudKit Console and check that development and production match.
3. Run `scripts/test_release_dispatch.sh`. With `--full` it also archives and exports, without an upload. It expects the store text in `marketing/app-store/v<version>/metadata/`. Compare that text with the live listing first, because the listing can be edited without this repository. The text in `marketing/app-store/v2027.1.1/metadata` has not been compared or approved yet: the owner approves the text of the version after this comparison and before it is sent.
4. Archive and export without touching the store:

   ```bash
   scripts/release_to_asc.sh --skip-upload
   ```

   A build that passes the checks stays in a new folder under `~/Library/Developer/Termex/Releases`, or under `TERMEX_RELEASE_DIR`. Keep the archive: it holds the crash symbols. `--archive-path`, `--export-path` and `--ipa-path` choose other places. The file `.ipa.source` next to the build names its commit. The script never replaces an existing one: it stops before the build, or keeps the new build and prints the lines when one appears meanwhile. Do not upload a build whose record says `state modified`.
5. Upload that file, and wait until App Store Connect reports the build as `VALID`. `scripts/release_to_asc.sh --upload-ipa "$IPA" --skip-metadata-sync` checks the commit record first; the direct command does not:

   ```bash
   asc builds upload --app "$APP_ID" --platform IOS --ipa "$IPA" --version "$VERSION" --build-number "$BUILD" --checksum
   ```

   Without `--skip-metadata-sync`, the script sends the store text after the upload has succeeded, for every locale folder of the version, and it fails when App Store Connect refuses a text. A retry that sends metadata also requires the current checkout to be clean and its commit to be on the remote `main` branch.
6. Create the store version if it does not exist, apply the text with `asc localizations update` and `asc review details-update`, and attach the build with `asc versions attach-build`.

   Before step 4, settle the export classification if `docs/legal` does not hold it yet, because the archive carries the setting with it. `ITSAppUsesNonExemptEncryption` in `Termex/Resources/Termex-Info.plist` is false and the repository gives no reason. Have the classification checked, record the answer and its reason in `docs/legal`, and change the setting only if the answer is not "exempt". A build that was archived before such a change has to be archived and uploaded again. Use this record:

   > Export classification of Termex
   >
   > Termex sets ITSAppUsesNonExemptEncryption to false. Besides the system libraries it contains these components with their own cryptography: Swift Crypto with CryptoExtras (BoringSSL), swift-nio-ssh, CBcrypt and SSHHybridKEX. They serve SSH connections, key files and encrypted server archives.
   >
   > Assessment: [exempt / not exempt], because [reason and rule].
   > Available in France: [yes / no], [consequence].
   > Checked by [name or role] on [date]. Check again when one of these components changes.

7. Run `asc validate`. Submit with `asc review submit` only when it reports no blocking problem.
8. Read the version and the submission back with `asc versions view` and `asc review submissions-get`. After the release, check the public listing.

A faulty submission can be withdrawn with `asc review submissions-cancel` before it is released. After that, the way back is a new build with a higher number.

The script uses Apple's `rsync` for the export, and checks the bundle identifier, version and build number of the exported app and its widget. It also checks that the signed app has `aps-environment` set to `production`. The App ID needs the Push Notifications capability for this. Without it, signing a device build or the archive fails, unless Xcode is allowed to add the capability itself, because the provisioning profile does not cover the entitlement. A simulator build does not need it.

## Vendored code

`Packages/SwiftTerm` and `Packages/swift-nio-ssh` are maintained in this repository. Change them only when the task needs it.

The SSH fork is based on Joannis `swift-nio-ssh` 0.3.5 at `791437a67f5394b13060314c778c0f63124803b1`. Its tests in `Tests/NIOSSHTests` come from upstream. Some carry changes for the fork's parser roles, version rules, authentication responses, packet limits and flow-control window. Certificate tests create their signing keys in memory. `AgentForwardingWireTests.swift` covers Termex's own agent request. After a change to the fork, run its tests and `scripts/check_ssh_peer.sh`.

Before every App Store release, read the release notes and security advisories of `apple/swift-nio-ssh` and of the fork since the last check, and port the fixes that concern the client. Write the version that was checked and what was ported into the pull request. The copy stays on the fork because Termex needs its registration of RSA and security-key algorithms and its replaceable key exchange and transport protection, which a move to Apple's library would have to bring along.

## Files that stay out of Git

Do not commit `/tmp/termex-ui-test-config.plist`, login files of test machines, App Store Connect keys, build output, `artifacts/`, archives or generated screenshots.
