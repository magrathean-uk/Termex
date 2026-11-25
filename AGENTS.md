# Termex project context

Remote: `magrathean-uk/Termex` (private). Release target: `6.1` (`24`). The Xcode project records the version; App Store text is under `marketing/app-store/v6.1/metadata/`.

## Repository and references

- [README](./README.md) and [Runbook](./docs/development/runbook.md) describe the product and development setup.
- [File transfer guide](./docs/guides/file-transfer.md) describes SFTP and transfer UX.
- Termex is a Swift 6 / SwiftUI iOS app. The local scheme is `Termex (Dev)` and the release scheme is `Termex (Release)`; shared scheme definitions are in `Termex.xcodeproj/xcshareddata/xcschemes/`.
- App code is under `Termex/App`, `Termex/Core`, `Termex/Features`, `Termex/Shared`, and `Termex/UI`. Tests are in `TermexTests` and `TermexUITests`.
- Local SwiftPM packages under `Packages/` include `SSHCore`, `TerminalKit`, `AgentKit`, `ConfigKit`, and `MoshCore`, plus vendored `SwiftTerm` and `swift-nio-ssh`.
- `TermexWidgets/` contains the Live Activity/widget extension. `scripts/` contains live SSH fixture, feature gate, metadata sync, and release tooling.
- Transport and terminal behaviour includes strict concurrency, known-host verification, tmux resume, SFTP, and port forwarding. Credentials use Keychain or 1Password, and diagnostics are local.

## Command reference

The shared `~/dev/machine/bin/build-env.sh` provides `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE`. Scripts read `TERMEX_BUILD_ENV` (else `./build-env.sh`, then `../build-env.sh`, neither of which exists here), so run them with `export TERMEX_BUILD_ENV=~/dev/machine/bin/build-env.sh`.

```bash
source ~/dev/machine/bin/build-env.sh; export TERMEX_BUILD_ENV=~/dev/machine/bin/build-env.sh
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build   # or test
cd Packages/SSHCore && swift test      # and TerminalKit, ConfigKit, AgentKit
./scripts/run_full_feature_gate.sh
./scripts/test_release_dispatch.sh ; ./scripts/release_to_asc.sh --skip-upload
```

There is no repo-level SwiftLint, SwiftFormat, or standalone type-check command. Package tests, Xcode builds, UI tests, live SSH fixtures, and release scripts cover different parts of the app.

Local/generated state includes `DerivedData/`, `.build/`, `.swiftpm/`, `artifacts/`, `.xcuserdatad/`, local plists, screenshots, and `/tmp/termex-ui-test-config.plist`.

The workstation environment is loaded from `~/dev/machine/env.zsh`. Its routed locations include `$TMPDIR` for session scratch, `$CLEAN_DEV_BUILDS` for throwaway build output, and tool-specific cache variables. `.clean-development.json` describes this project's build and dependency directories.

<!-- clean-development-policy:v6 -->
