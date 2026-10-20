# AGENTS.md

Start here for every Termex task. Keep this file short; move deep notes to README, RUNBOOK
or docs. Remote: `magrathean-uk/Termex` (private). Release target: `6.0` (`23`). The Xcode
project is the version source of truth; App Store text lives under
`marketing/app-store/v6.0/metadata/`.

## Read first

- [README](./README.md), [Runbook](./docs/development/runbook.md),
  [File transfer guide](./docs/guides/file-transfer.md) when touching SFTP or transfer UX,
  and `Termex.xcodeproj/xcshareddata/xcschemes/`.

## Repo shape

- Swift 6 / SwiftUI iOS app. Main local scheme `Termex (Dev)`; release `Termex (Release)`.
- App code under `Termex/App`, `Termex/Core`, `Termex/Features`, `Termex/Shared`,
  `Termex/UI`. Tests in `TermexTests` and `TermexUITests`.
- Local SwiftPM packages under `Packages/`: `SSHCore`, `TerminalKit`, `AgentKit`,
  `ConfigKit`, `MoshCore`, plus vendored `SwiftTerm` and `swift-nio-ssh`.
- `TermexWidgets/` owns the Live Activity/widget extension. Scripts under `scripts/` are
  the source of truth for live SSH fixtures, feature gates, metadata sync and release.

## Commands

Source the workstation-local `build-env.sh` first (excluded from Git; must provide
`XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE`; scripts also accept `TERMEX_BUILD_ENV`
and fall back to `../build-env.sh`). If none exists, report the blocker rather than
inventing paths. Run every command through Clean Development.

```bash
source ./build-env.sh
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build   # or test
cd Packages/SSHCore && swift test      # and TerminalKit, ConfigKit, AgentKit
./scripts/run_full_feature_gate.sh
./scripts/test_release_dispatch.sh ; ./scripts/release_to_asc.sh --skip-upload
```

No repo-level SwiftLint/SwiftFormat/typecheck; use build and tests as the compile gate.

## Rules

- Keep secrets in Keychain or 1Password (vault `Personal`), never in repo docs or source.
- Preserve strict-concurrency assumptions, known-host enforcement and tmux resume.
- Treat local packages and vendored SSH code as source of truth; do not update vendored
  upstreams casually. Run `SSHCore` and `TerminalKit` tests when touching transport,
  terminal, SFTP, known-host, tmux or port-forwarding code.
- Do not edit generated/local state (`DerivedData/`, `.build/`, `.swiftpm/`, `artifacts/`,
  `.xcuserdatad/`, local plists, generated screenshots). Keep live SSH fixtures and
  `/tmp/termex-ui-test-config.plist` local. If the worktree is dirty, work on top of it.
- No Sentry or external crash telemetry. Legal files are owner-controlled. Next release
  applies `NEXT-RELEASE-URLS.md`, then remove it.

## Models

Claude Code (Opus 5.5 / Fable for design and review, Sonnet 5.5 for implementation) or
Codex `gpt-6.1-sol` (`gpt-6-luna` for swarm). Complete the authorised task through
implementation and relevant verification; make routine choices yourself; keep changes
small; distinguish local checks from device and live-service evidence.

## Done when

Relevant build, package, UI, live SSH or release checks were run (or a blocker is listed
with the exact missing prerequisite); docs and commands updated if workflow changed;
secrets, fixture plists, derived data and generated artifacts not committed; the final
response names the verification run, result, blockers and the next useful follow-up.

<!-- clean-development-policy:v4 (clean-development 0.6.0; canonical: bolyki-dev/clean-development/docs/policy-snippet.md) -->
## Clean development (mandatory)

- Storage is routed for you: every zsh loads `~/dev/machine/env.zsh`; hooks pin the mode per session (`$CLEAN_DEV_MODE` is `external` when the 4TB is attached, else `internal`). Do not wrap commands, override or unset the routed variables.
- Temp files go to `$TMPDIR` (session scratch, deleted at session end), throwaway build output to `$CLEAN_DEV_BUILDS`, caches wherever their variables point. Never write caches, builds or temp files into `~`, `~/dev` or this repo outside its git-ignored build directories.
- Internal mode: before any download or build likely over 5 GB, stop and ask G (suggest waiting for the 4TB).
- This repo's `.clean-development.json` (schema v2) lists its git-ignored `buildDirs`/`depDirs`; keep it accurate when the build layout changes.
- No dot-folders in `~` or `~/dev`. `.env` files stay git-ignored; read them only when the task needs them; never commit them.
