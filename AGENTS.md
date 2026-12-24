# Termex

Termex is a free, MIT-licensed SSH client for iPhone and iPad, written in Swift 6 and SwiftUI. Terminal sessions run in tmux on the server, so they outlive a dropped connection or an app restart. This repository is public: everything committed here can be read by anyone.

## Layout

- `Termex/App/` starts the app and wires scenes, `Termex/Core/` holds SSH, security, storage, sync, diagnostics and transfers, `Termex/Features/` holds the screens, `Termex/UI/` and `Termex/Shared/` hold shared interface code.
- `Packages/` holds the local Swift packages:
  - `SSHCore`: connections, authentication, host keys, SFTP, forwarding.
  - `SSHHybridKEX`: the post-quantum key exchange.
  - `TerminalKit`: terminal input and output without the app.
  - `ConfigKit`: `ssh_config` parsing. `AgentKit`: SSH agent. `MoshCore`: the wrapper around the prebuilt Mosh binary.
  - `SwiftTerm` and `swift-nio-ssh`: vendored forks with Termex changes. `magrathean-stats`: a vendored copy whose source of truth is another repository.
- `TermexTests/` holds unit and integration tests, `TermexUITests/` the interface and screenshot tests, `TermexWidgets/` the Live Activity and widgets.
- `fuzz/` holds parser fuzzing for Linux, `scripts/` the live-test, gate and release scripts, `marketing/app-store/` the store text and images.

`docs/architecture.md` describes how these parts work together at run time.

## Build and test

Run commands from the repository root. Start with the package you changed, because a package test takes far less time than an app build:

```bash
swift test --package-path Packages/ConfigKit --force-resolved-versions
swift test --package-path Packages/SSHCore --force-resolved-versions
swift test --package-path Packages/TerminalKit --force-resolved-versions
swift test --package-path Packages/AgentKit --force-resolved-versions
swift test --package-path Packages/SSHHybridKEX
swift test --package-path Packages/swift-nio-ssh
```

`--force-resolved-versions` keeps the committed dependency versions. The last two packages have no `Package.resolved`, so they run without it. SSHCore needs macOS; ConfigKit, AgentKit, TerminalKit and swift-nio-ssh also run on Linux. The live tests in SSHCore skip themselves without a server: report them as skipped, not as passed.

Build the app with the shared `Termex (Dev)` scheme. Set `DERIVED_DATA` to a folder outside the checkout first:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED_DATA" build
```

For app tests, choose a simulator that is installed and name the test classes you need:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,id=SIMULATOR_UDID' -derivedDataPath "$DERIVED_DATA" \
  -parallel-testing-enabled NO -only-testing:TermexTests/QuickConnectParserTests test
```

To run all of `TermexTests`, use `-only-testing:TermexTests -skip-testing:TermexTests/SavedSSHOpenSSHPeerTests`, because that class needs two OpenSSH servers on your own machine. Do not run `test` without a filter: it also starts the live and screenshot tests.

There is no linter or formatter. The compiler, with strict concurrency on, is the static check. Hosted CI is switched off except for the code scanning, so nothing else checks a change unless you run it.

## What must stay true

Sessions:

- The connection, the tmux session on the server and the state the app restores are three separate things. Never treat one as proof of another. A dropped connection does not mean that the session ended.
- Restarting or restoring the app never ends or replaces a tmux session that still exists, unless the user agrees. They may have work running there.
- A late result from an old connection attempt must not change a newer one. Cancelling, timing out and finishing late all need handling, on every path that does the same job.

Security:

- Every connection checks the host key. A new key needs the user's consent and a changed key is never accepted silently. Jump hosts, SFTP, forwarding and agent forwarding use the same check.
- Passwords, passphrases and private keys live in the Keychain only: not in SwiftData, CloudKit, logs, diagnostics or test fixtures.
- Jump hosts never receive agent forwarding, and a session forwards only an agent that its own caller supplied.
- When input is ambiguous, refuse it or ask. This applies to host lines, `ssh_config` blocks, archive contents and escape sequences.
- Diagnostics redact first and stay readable second. They leave the device only when the user shares them. Do not add another crash or analytics service.
- Anonymous usage counts are separate from diagnostics and always on, without a setting. They never carry an identifier, host name, command or key.

Data:

- A failed or partial operation leaves the user's existing file, key or record as it was. Check a download before it replaces a file.
- Removing a saved record deletes its secret only after the change has been saved.
- With iCloud sync on, keep a reference that looks broken until an import has finished. A wrong removal reaches every device.

Terminal input:

- In Force Line Mode nothing reaches the server before Enter, except replies the terminal must send by itself.

Demo mode never connects to a server. App Review uses it to reach every feature, so extend it when a new feature needs a server.

## Working rules

- Keep the two vendored forks and their notices separate from app changes, and change them only when the task needs it. A fork that drifts for other reasons is hard to update.
- Do not edit `Packages/magrathean-stats` here. The next copy would overwrite the change.
- Use made-up hosts, accounts, keys and output in tests, screenshots and issues. Never commit a real endpoint, terminal content, a transfer or a path from your own machine.
- A fix needs a test that fails without it. Search for the other places that do the same job, because a fix often reaches only one of them.
- A UI test runs in the full gate by default. Name one that needs a server in `UI_LIVE_TESTS` in `scripts/ui_test_common.sh`.
- After a dependency change, correct `NOTICE` and run `scripts/check_third_party_versions.py`. The pages in `docs/legal/` need approval.
- New user-visible behaviour goes into `CHANGELOG.md`. Changed commands or setup go into the runbook.

## What needs separate approval

Get the owner's approval for each of these before you start. They reach other machines, the store or users:

- Any run against a server that is not on your own machine. `scripts/run_live_ui_tests.sh`, `scripts/run_vm_matrix_ui_tests.sh`, `scripts/prepare_live_ssh_ui_fixture.sh` and `scripts/run_full_feature_gate.sh` always need approval. The runbook lists what each one needs and changes.
- Signing, uploading, submitting or releasing a build, and any change in App Store Connect. `scripts/release_to_asc.sh` needs approval with any flags, because it signs the build with the account's key even when `--skip-upload` leaves the store unchanged.
- Changing the SwiftData schema, the archive format or `LICENSE`, `NOTICE` and `docs/legal/`.
- Switching hosted CI on.

Never put another company's trademark in the app name, subtitle or promotional text.

## Where things are recorded

- `docs/development/runbook.md`: setup, live tests, release steps.
- `docs/DECISIONS.md`: rulings that still apply. Read it before you change terminal input, archive import, diagnostics or usage counts.
- `docs/PASSOVER.md`: open work and known problems.
- `CHANGELOG.md`: what each version changed.
- The version and build number are in the Xcode project.

## Done

A change is done when the smallest check that covers it has passed and you can say which one it was. App code needs an app build and the test classes for what you changed. Transport, SFTP, host key, tmux and forwarding changes need the SSHCore and TerminalKit tests as well. A screen or restoration change also needs a look at that screen or path in a simulator. If a check could not run, name it and say what is missing.
