# AGENTS.md

Read in this order:

- [Root AGENTS](/Users/bolyki/dev/source/AGENTS.md)
- [Agent index](/Users/bolyki/dev/source/AGENT_INDEX.md)
- [README](./README.md)
- [FEATURES.md](./FEATURES.md)
- [HOW_IT_WORKS.md](./HOW_IT_WORKS.md)
- [RELEASE_NOTES.md](./RELEASE_NOTES.md)

Rules:

- Source `/Users/bolyki/dev/source/build-env.sh` before build, test, or release work.
- Keep secrets in Keychain-backed storage.
- Preserve strict concurrency and SSH trust handling.
- Avoid changing vendored package output unless the package source changes.
- Use `~/dev/creds/` for signing and auth references.

Common commands:

- App build: `xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build`
- Package tests: `cd Packages/SSHCore && swift test` and `cd Packages/TerminalKit && swift test`
- Full feature gate: `./scripts/run_full_feature_gate.sh`
- Live SSH fixture prep: `TERMEX_TEST_TARGET_HOST=HOST TERMEX_TEST_PROVISION_USER=USER bash scripts/prepare_live_ssh_ui_fixture.sh`
- Live onboarding UI test: `xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,id=SIMULATOR_ID' -only-testing:'TermexUITests/TermexUITests/testOnboardingCreatesServerAgainstLiveSSHWhenConfigured' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" test`
- Live UI suites: `TERMEX_UI_TEST_SET=smoke bash scripts/run_live_ui_tests.sh` or `TERMEX_UI_TEST_SET=full bash scripts/run_live_ui_tests.sh`

Release workflow:

- Preflight release config with `./scripts/test_release_dispatch.sh`
- Run full local release preflight with `./scripts/test_release_dispatch.sh --full`
- Build release IPA without upload via `./scripts/release_to_asc.sh --skip-upload`
- Upload with `./scripts/release_to_asc.sh`

UI test notes:

- Prepare one or two real-VM fixtures with `scripts/prepare_live_ssh_ui_fixture.sh`; it writes `/tmp/termex-ui-test-config.plist` for the live UI tests.
- Live SSH UI tests read `TERMEX_UI_TEST_LIVE_HOST` and `TERMEX_UI_TEST_LIVE_USERNAME`, with optional `TERMEX_UI_TEST_LIVE_NAME`, `TERMEX_UI_TEST_LIVE_PORT`, `TERMEX_UI_TEST_LIVE_JUMP_HOST`, `TERMEX_UI_TEST_KEY_NAME`, and `TERMEX_UI_TEST_KEY_TEXT`
- Extra live UI coverage also reads password, certificate, and jump-host vars such as `TERMEX_UI_TEST_PASSWORD_*`, `TERMEX_UI_TEST_CERT_*`, and `TERMEX_UI_TEST_JUMP_*`
- UI tests also read `/tmp/termex-ui-test-config.plist` when those env vars are not set
- Marketing screenshots come from `TermexUITests/MarketingScreenshotTests.swift` and save to `~/Desktop/TermexScreenshots/<device-family>/`
