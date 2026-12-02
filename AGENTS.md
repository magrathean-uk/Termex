# Termex project context

Remote: `magrathean-uk/Termex` (public). Release target: the free, MIT-licensed `6.4` candidate at build 29. Build 27 is held; build 28 is uploaded and attached, and is superseded only when build 29 qualifies. The app price is already $0 and the 7-day trial is off sale. Preserve the existing $0 lifetime unlock for live 6.3 until verified public distribution of 6.4; the yearly product requires the App Store Connect Account Holder to remove from sale. The Xcode project records the version. App Store text is under `marketing/app-store/v6.4/metadata/`.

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
./scripts/test_release_dispatch.sh
./scripts/release_to_asc.sh --skip-upload --skip-metadata-sync
```

There is no repo-level SwiftLint, SwiftFormat, or standalone type-check command. Package tests, Xcode builds, UI tests, live SSH fixtures, and release scripts cover different parts of the app.

Local/generated state includes `DerivedData/`, `.build/`, `.swiftpm/`, `artifacts/`, `.xcuserdatad/`, local plists, screenshots, and `/tmp/termex-ui-test-config.plist`.

The workstation environment is loaded from `~/dev/machine/env.zsh`. Its routed locations include `$TMPDIR` for session scratch, `$CLEAN_DEV_BUILDS` for throwaway build output, and tool-specific cache variables. `.clean-development.json` describes this project's build and dependency directories.

## Production autopilot

G's 1 December 2026 grant and 2 December instruction authorise the current lead to publish the free, OSS 6.4 candidate through the existing iOS App Store listing `6759266993` (`com.magrathean.TermexApp`). Use build 29; build 27 remains held. Build 28 stays attached until build 29 qualifies, then mark it superseded. The app price is already $0 and the 7-day trial is off sale. Keep the $0 lifetime unlock available for live 6.3 until verified public distribution of 6.4. Removing the yearly product from sale requires the App Store Connect Account Holder. The legacy job runner remains off.

1. Freeze one source SHA. Pass the safety regressions, independent direct and jump OpenSSH checks, the unlimited-server regression, vendor suite and scoped Xcode lanes. Verify on a clean install and upgrade that the terminal, SFTP, port forwarding, workspaces and snippets open without a purchase prompt. Keep the gate results, archive metadata, signed IPA SHA-256 and read-only App Store Connect build-number check in the candidate receipt. Any required failed or missing check holds the build.
2. Run `scripts/release_to_asc.sh --skip-upload --skip-metadata-sync` with explicit output paths. Verify the exported IPA and its digest against the receipt before `asc --profile magrathean-recovery builds upload --app 6759266993 --platform IOS --ipa "$ipa" --version 6.4 --build-number "$build" --checksum`. Wait for the exact build to become `VALID` using `asc builds wait` with the app, version, platform and build number.
3. On the same profile, use `asc versions list` and create 6.4 for `IOS` only if absent, with `--release-type AFTER_APPROVAL`. Use `asc versions update --version-id "$version_id" --release-type AFTER_APPROVAL` if an eligible draft already exists. Apply the local 6.4 metadata and review notes, confirm the app price is $0 and the trial remains off sale, then attach the exact build ID with `asc versions attach-build`. Do not remove IAP availability before 6.4 is publicly distributed. Run `asc validate --app 6759266993 --version-id "$version_id" --platform IOS --ipa "$ipa"`. Submit after zero validation blockers. Use `asc review submit --app 6759266993 --version-id "$version_id" --build-id "$build_id" --confirm`.
4. Read back `asc versions view --version-id "$version_id" --include build,appStoreVersionSubmission` and `asc review submissions-get --id "$submission_id"`. Record the attachment, submission state and `AFTER_APPROVAL`. When distributed, verify 6.4 on the public App Store listing and record the result. Only after this readback, remove the $0 lifetime unlock from sale so live 6.3 remains usable until replacement. The yearly product requires the App Store Connect Account Holder to remove from sale. If Apple is still reviewing, checkpoint the state and the next agent readback.
5. Before distribution, cancel a faulty pending submission using `asc review submissions-cancel --id "$submission_id" --confirm` and confirm withdrawal in ASC. Keep 6.3 serving with its $0 lifetime unlock available, and fix forward with a fresh build number. After public distribution, the recovery path is a separately gated corrective build. Route only a concrete physical, account or reserved action to G.

<!-- clean-development-policy:v6 -->
