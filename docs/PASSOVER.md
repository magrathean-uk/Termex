# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- G expanded the active Codex Goal on 1 December to continue the December review. Work through the [numbered review items and findings](/Users/bolyki/dev/records/Termex/plan-review-2026-12/implementation/STATUS.md), with quality and native design work in sequence.
- Keep the December review backlog and existing build 28 receipt. Build 28 is the prior paid-flow candidate and must not be reused for the free OSS app. The Xcode project's current build is the replacement candidate; mark 28 superseded only after it qualifies.
- G's free-app instruction extends the production grant, which covers any version (G, 9 December 2026). The lead owns App Store Connect and GitHub mutations; additional review work uses normal local integration gates.
## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | yes | yes | Archived candidate source `4e747066ab4068dea08716ce94b9ed0f0ccd779a`. Later documentation commits checkpoint the release. The existing `v6.4` tag at `4fab435` identifies held build 27. |
| `oss-free-20261202` | no | no | App and current-doc changes committed at `7f0c42bb077fe576bd08085f13da9b7997e03b86`, with the follow-up fixes on this branch. It is two commits behind updated `origin/main`; integrate onto current main. |

The public UK listing still returns 6.3 (26). App Store Connect holds 6.4 draft `3d19d7a8-67aa-47e7-813e-36cf5c0216ee` at `PREPARE_FOR_SUBMISSION`, with `AFTER_APPROVAL`, the 6.4 en-GB metadata and build 28 (recorded 2 December; re-read with `asc versions list` before acting) (`ea255d36-529d-41aa-838e-e4e8369c6c71`, `VALID`). The readiness check against that attached build and signed IPA reported zero blockers; the dry-run named the same IDs. The app price is already $0 and the 7-day trial is off sale. Keep the $0 lifetime unlock available while 6.3 is live. After the current build qualifies, replace build 28 in the draft; only after verified public distribution of the replacement remove the lifetime unlock from sale. Removing the yearly product requires the ASC Account Holder.

**6.4 (27) held. The upload and submission request is retired (D68).** The retained archive and IPA document the old build. Its gate exited 1, with three failing StoreKit cases, a vendor suite that did not build, and missing live SSH coverage. The replacement requires fresh evidence. Packet: `/Users/bolyki/dev/records/Termex/plan-review-2026-12/`.

The signed IPA and archive for build 28 are under `/Volumes/4TB/dev/assets/Termex/releases/Termex-6.4-28.*`. IPA SHA-256 `272bbf3ed5ec4175a5ab3e7a0b89ade2faf032a691e787e01b0455dd65d8020c`. The [single candidate receipt](/Users/bolyki/dev/records/Termex/corrective-6.4/CANDIDATE.md) records its archive metadata, OpenSSH direct and jump, changed-pin rejection, failed-file and failed-delete preservation, historical StoreKit Buy and Restore, vendor 321/321 and scoped Xcode. The final keyboard repair passed three affected UI checks. Build 27 has an empty `AWAITING_UPLOAD` reservation and no processed build. The archive worktree at `/Volumes/4TB/dev/work/worktrees/Termex/december-64-replacement` retains that frozen source.

The old signed-device StoreKit sandbox check remains recorded for historical build 28; the free-app candidate has no purchase sandbox lane. The reachable iPhone contains the owner's public Termex 6.2 (25) installation. The iPad is paired and has no trusted CoreDevice connection. A paired test device is requested in the [digest](/Users/bolyki/dev/planner/digest/inbox/2026-12-01-termex-sandbox-device.md). The overnight slot is authorised for W04 and W05 while the persistent Goal stays paused. The [review implementation record](/Users/bolyki/dev/records/Termex/plan-review-2026-12/implementation/STATUS.md) carries the exact December review progress and remaining evidence.

Deferred (not blocking): 6.4: #56 review finding 1 (pending child channels accumulate on a kept transport when a peer answers keepalives but never confirms opens), #56 finding 2 jump-host remainder (black-holed proxy route waits for the jump host's CHANNEL_CLOSE reply; bounded by its keepalive), testLateStartedProbeKeepsItsWindow wall-clock sensitive under heavy load, #55 value-type agent providers report active forwards inactive and leave closed connections pooled, #55 wire-test teardown/activation timeout, #55 lens lows (duplicated gate predicate), #56 exec timeout is a whole-command deadline. 6.3: session-engine mediums 7-9 of review-63-session-engine and 6-9 of check-63-session-engine, blocker 3 and the SSHCore half of blocker 2 (D49); #33 implicit default identity displacing a selected key (pre-existing), SshConfig negated Host patterns, IdentityFile not accumulated across blocks, library-default HostKeyAlgorithms pinning; #48 Alt+emoji Backspace, production toolbar call untested, kitty report-all CSI-u in line mode; #51 500 ms loopback timing low; data-maintenance import-event store filter (D34); keeping the Add Server draft across the paywall (D31).

For future scoped runs use the touched package's `swift test` and touched TermexTests class selectors through `hostload`. The general app lane excludes the mandatory saved-route fixture class, which runs separately with both OpenSSH peers. The unfiltered Dev test command needs the live fixture or a scoped command. Use simulator UDIDs for Xcode destinations. The legacy dev-autopilot job stays off.

Reviews keep finding (paste into every coding brief):
1. The fix lands on one path but not its sibling.
2. Cancellation, timeout and late-completion paths unhandled.
3. Case- or spelling-sensitive host, user or name matching.
4. Partial failure that loses data.
5. Tests that pass without the fix.
6. Ambiguous input treated as safe.
7. Duplicate ids trapping or dropped silently.

## 4. Open backlog
- M2 needs the current free-app candidate (version and build in the Xcode project) to pass its host-gated lane, replace 28 in the draft, pass App Review, and receive public readback. Preserve build 28's receipt as historical evidence; do not reuse it. Keep the lifetime unlock on sale until the replacement version is publicly distributed.
- W04 upload-staging reclamation passed 78 tests and was integrated at `9c028b0`. W05 was integrated at `629dcd6` after live OpenSSH authentication, tmux session continuity and cleanup after `SIGTERM`. The next product milestone stays parked. Its work is tracked in the review implementation record.
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.

## 5. Next 3 actions
1. Integrate the OSS commit and this follow-up onto current `main`; run the scoped hostload Xcode test when admitted and complete the required feature smoke checks.
2. Freeze the current build, qualify it, then have the lead attach it to the existing draft and submit under Production autopilot. Keep the $0 lifetime unlock available while 6.3 remains live.
3. Verify the public listing of the new version. After verified distribution, remove the lifetime unlock from sale; route removal of the yearly product through an ASC Account Holder. Keep the next product milestone parked until authorised.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- December corrective release: one bounded in-session Codex worker at a time and one fresh-context correctness review on the frozen change. Use the host build and simulator gates.
- Release policy: no GitHub Releases (G, 25 Nov 2026). Follow Production autopilot in AGENTS.md for the approved free replacement release. Preserve the old `v6.4` tag as the source marker for held build 27.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
- Post-auth rekey stall (crypto chat review, 5 Dec 2026, pre-existing at c71637b): after a server-forced rekey (OpenSSH 10.5, `RekeyLimit 256`) both sides exchange NEWKEYS, then the client sends nothing and the session hangs; same with curve25519 and mlkem768x25519. Evidence: `~/dev/records/crypto/jobs/r2-termex/result.md`, Medium 2.

## 8. Free-app conversion follow-up

Commit `7f0c42bb077fe576bd08085f13da9b7997e03b86` removes app purchase and StoreKit paths, their project configuration, the paywall UI, and server and feature purchase gates; it retains demo mode and its preference migration. It adds a regression for saving and importing more servers than the previous cap, updates current 6.4 metadata and runbook, and sets build 29. No Xcode compile or test has run: `hostload` refused the Swift parse with exit 75 due to memory pressure level 2. `plutil`, scheme XML and `git diff --check` passed.

The follow-up removes the deleted commerce test invocation from `scripts/run_full_feature_gate.sh` while preserving the general app and package stages. It restores this passover's December review backlog and build 28 receipt. Integrate both commits onto current `main`; that branch is two commits ahead of this worktree's base. Preserve the lifetime unlock until the current build qualifies, replaces build 28 in the draft, and is publicly distributed. The yearly product requires an ASC Account Holder to remove from sale.

When hostload admits the Apple test lane:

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
