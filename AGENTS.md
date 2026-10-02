# AGENTS.md

Start here for every Termex task. Keep this file short and practical; move deep feature notes to README, RUNBOOK, or docs.

Release target: `6.0` (`22`). The Xcode project is the version source of truth; App Store text lives under `marketing/app-store/v6.0/metadata/`.

## Read First

- [README](./README.md)
- [Runbook](./docs/development/runbook.md)
- [File transfer guide](./docs/guides/file-transfer.md) when touching SFTP or transfer UX.
- `Termex.xcodeproj/xcshareddata/xcschemes/`

## Repo Shape

- Swift 6 / SwiftUI iOS app. Main local scheme: `Termex (Dev)`. Release scheme: `Termex (Release)`.
- App code lives under `Termex/App`, `Termex/Core`, `Termex/Features`, `Termex/Shared`, and `Termex/UI`.
- Tests live in `TermexTests` and `TermexUITests`.
- Local SwiftPM packages live under `Packages/`: `SSHCore`, `TerminalKit`, `AgentKit`, `ConfigKit`, `MoshCore`, plus vendored `SwiftTerm` and `swift-nio-ssh`.
- `TermexWidgets/` owns the Live Activity/widget extension.
- Scripts under `scripts/` are the source of truth for live SSH fixtures, feature gates, metadata sync, and release checks.

## Commands

Expected local setup:

```bash
source ./build-env.sh
```

The workstation-local `build-env.sh` is excluded from Git and must provide `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE`. Scripts also accept `TERMEX_BUILD_ENV` and fall back to `../build-env.sh` when the local file is absent. If no environment file exists, list that as a blocker rather than inventing paths or committing local secrets.

Build:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

App tests:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" test
```

Package tests:

```bash
cd Packages/SSHCore && swift test
cd Packages/TerminalKit && swift test
cd Packages/ConfigKit && swift test
cd Packages/AgentKit && swift test
```

Full feature gate:

```bash
./scripts/run_full_feature_gate.sh
```

Release checks:

```bash
./scripts/test_release_dispatch.sh
./scripts/test_release_dispatch.sh --full
./scripts/release_to_asc.sh --skip-upload
```

No repo-level SwiftLint, SwiftFormat, or standalone typecheck command is present. Use build and tests as the compile/typecheck gate unless a task adds a real tool.

Run every command above through Clean Development, as the next section requires.

<!-- clean-development-policy:v1 (canonical text: ~/dev/source/dev-bootstrap/snippets/clean-development-policy.md) -->
## Clean development (mandatory)

This project follows [Clean Development](https://github.com/magrathean-uk/clean-development) and the machine rule that nothing creates tool state under `~` (only the allow-listed agent homes).

- The shell environment comes from `~/.zshenv`, which loads `~/dev/env.zsh`. It routes every tool home and cache (`CARGO_HOME`, `RUSTUP_HOME`, `XDG_*`, `BUNDLE_USER_HOME`, `npm_config_cache`, `XCODE_DERIVED_DATA_PATH`, ...) and switches telemetry off. Never unset, override or bypass those variables. If a script needs a scrubbed environment, re-export them with `source ~/dev/env.zsh`.
- Run builds, tests, installs and anything else that writes caches or build output through Clean Development: `clean-development run --session session-only -- <command>`. Follow its docs and keep its receipts.
- Do not add installers or scripts that default into `~` (`~/.cargo`, `~/.rustup`, `~/.cache`, `~/.npm`, `~/.swiftpm`, `~/.gradle`, ...) and do not hardcode `$HOME` paths for caches; use the routed variables.
- Before finishing, run `dev-env-check` (must pass) and `dev-audit` (no new entries in `~`). If your work caused a violation, fix the cause in the repo and say so.

## Rules

- Before build, test, or release work, verify the local or configured build-env file exists and source it.
- Keep secrets in Keychain or structured local `~/dev/creds/` material, never in repo docs or source.
- Preserve strict-concurrency assumptions, known-host enforcement, and tmux resume behavior.
- Treat local packages and vendored SSH code as source of truth; do not update vendored upstreams casually.
- Do not edit generated/local state unless the task needs it: `.derived-data/`, `DerivedData/`, `.build/`, `.swiftpm/`, `artifacts/`, `diagnostics/`, `.xcuserdatad/`, `xcuserdata/`, local plists, and generated screenshots.
- Run `Packages/SSHCore` and `Packages/TerminalKit` tests when touching transport, terminal, SFTP, known-host, tmux, or port-forwarding code.
- Keep live SSH fixtures and `/tmp/termex-ui-test-config.plist` local only.
- If the worktree is dirty, assume user changes are intentional and work on top of the newest state.

## Telemetry

- Do not add Sentry or external crash telemetry. Keep diagnostics local unless a repo runbook says otherwise.

## Legal

- Legal files (`LICENSE`, `NOTICE`, `docs/legal/`, contributor terms, copyright and
  attribution strings) are owner-controlled: change them only on the owner's explicit
  instruction.

## Done When

- Relevant build, package, UI, live SSH, or release checks were run, or a blocker is listed with the exact missing prerequisite.
- Docs and commands were updated if the task changed workflow, setup, release, or test behavior.
- Secrets, fixture plists, derived data, and generated artifacts were not committed.
- Final response names verification run, result, blockers, and the next useful follow-up.

## Working guidance — GPT-6 Astra

Based on [OpenAI's Astra prompting guidance](https://developers.openai.com/api/docs/guides/latest-model#prompting-best-practices), reviewed 2026-09-19. These are working instructions, not a change to model or API settings.

- Complete the authorized task through implementation and relevant verification. Make routine choices yourself; ask only when a missing decision materially changes the result or requires new authority. Prepare reviewable work before requesting any necessary final approval.
- Current user instructions take precedence over repository and skill guidance within system and tool constraints. Preserve explicit exclusions and owner holds. Historical plans and session notes do not grant current authorization. If a file or skill blocks progress, identify its exact path and rule.
- Keep changes small and practical. Inspect current source and Git status, preserve unrelated work, and use existing conventions. Do not add speculative abstractions, dependencies, or unrelated cleanup. Commit, push, deploy, install, and live-service changes require authorization for that action.
- Use the reasoning effort the task needs. Follow explicit project delegation rules; otherwise use subagents only when requested, with bounded independent tasks and distinct file ownership. Batch independent reads; serialize dependent operations and conflicting edits.
- Run meaningful checks for the changed behavior and required project gates. Avoid tests that merely repeat low-impact edits. Broaden or repeat verification only after changes, failures, or unresolved concerns. Distinguish local checks from device, browser, and live-service evidence.
- Write concise, plain, outcome-first updates. State what changed, why, verification, and material gaps. Avoid filler and unnecessary formatting.
- Keep durable instructions in AGENTS.md and maintained product documentation. Do not create duplicate assistant instruction files or disposable plans, transcripts, status reports, and screenshots in source directories unless requested. Preserve source, tests, fixtures, assets, licences, and operational evidence regardless of who created them.

## Pending URL migration

The next release must apply [NEXT-RELEASE-URLS.md](NEXT-RELEASE-URLS.md): product sites moved to `https://magrathean.uk/solutions/<slug>/` and support addresses to `contact+<slug>@magrathean.uk`. Remove this section with that file once released.
