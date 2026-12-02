# Termex passover

Pick-up file for a fresh chat. Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in the Termex repository. Read this file and `AGENTS.md`, verify the branch and worktree, then resume the OSS conversion.

## 2. Goal
- Make Termex free and open source under MIT.
- Remove StoreKit, IAP, trial, entitlement, purchase and restore code, screens, project configuration and current workflow instructions.
- Make all existing app features available without payment, including on upgrade.
- The lead owns App Store Connect and GitHub mutations.

## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| `oss-free-20261202` | no | no | Isolated Termex app and documentation changes for lead integration. |

The GitHub repository is public. Build 28 is already uploaded and attached to the 6.4 draft. Build 29 is the current code candidate. The lead owns its App Store Connect price and IAP changes, upload and review.

The app removes the paywall and purchase manager, StoreKit product configuration, purchase and entitlement tests, and all server, SFTP, terminal and snippets purchase gates. Server creation and batch import have a focused regression above the former two-server cap. Demo mode remains local-only and preserves its current and legacy preference keys.

The current 6.4 App Store metadata and development runbook now describe the free app. Historical marketing records and prior decisions are retained. The MIT license and current copyright notices are handled by the lead's separate commit.

## 4. Checks
- Hostload currently refuses Xcode work at pressure level 2 with 44% memory compression. Do not bypass the Xcode gate.
- Run the single scoped Apple test lane with four Xcode build jobs when hostload admits it. It builds the app and runs `TermexTests/UnlimitedServerCreationTests`:

```bash
source ~/dev/machine/bin/build-env.sh
export TERMEX_BUILD_ENV=~/dev/machine/bin/build-env.sh
hostload run --pool xcode --strict --wait 0 --label termex-oss-free-tests -- \
  xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
  -destination "$TERMEX_UI_TEST_DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -parallel-testing-enabled NO -jobs 4 \
  -only-testing:TermexTests/UnlimitedServerCreationTests test
```

- Compile and run the app's feature smoke checks on a clean install and upgrade: terminal, more than two saved servers, SFTP, port forwarding, workspaces and snippets.
- XML and project-file checks are safe to run while Xcode is gated. Record exact commands and results.

## 5. Next actions
1. Complete static checks and commit the isolated worktree.
2. Send the commit SHA and gate limitation to the lead.
3. The lead integrates the commit, runs the admitted Xcode lane, and completes the already-authorised App Store Connect changes.

## 6. Historical release context
Build 27 remains held. Build 28 is the existing uploaded candidate and is not the source for this free-app change. Prior purchase, trial and sandbox notes in the append-only decision log describe historical releases.
