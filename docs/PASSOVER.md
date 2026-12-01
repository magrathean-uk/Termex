# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- G expanded the active Codex Goal on 1 December to continue the December review. Work through the [numbered review items and findings](/Users/bolyki/dev/records/Termex/plan-review-2026-12/implementation/STATUS.md), with quality and native design work in sequence.
- Complete the existing 6.4 release lane on the exact signed build 28 under its standing authority. Build 27 stays held. The signed-device dependency remains open while review implementation proceeds separately.
- The existing production grant names the corrective 6.4 only. Additional review work uses the normal local integration gates.
## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | yes | yes | Archived candidate source `4e747066ab4068dea08716ce94b9ed0f0ccd779a`. Later documentation commits checkpoint the release. The existing `v6.4` tag at `4fab435` identifies held build 27. |

The public UK listing still returns 6.3 (26). App Store Connect holds 6.4 draft `3d19d7a8-67aa-47e7-813e-36cf5c0216ee` at `PREPARE_FOR_SUBMISSION`. It has `AFTER_APPROVAL`, the 6.4 en-GB copy and review notes, and exactly build 28 (`ea255d36-529d-41aa-838e-e4e8369c6c71`, `VALID`). The readiness check against the attached build and signed IPA reported zero blockers. The dry-run names the same IDs. App Review submission awaits the signed-device sandbox result.

**6.4 (27) held. The upload and submission request is retired (D68).** The retained archive and IPA document the old build. Its gate exited 1, with three failing StoreKit cases, a vendor suite that did not build, and missing live SSH coverage. The replacement requires fresh evidence. Packet: `/Users/bolyki/dev/records/Termex/plan-review-2026-12/`.

The signed IPA and archive are under `/Volumes/4TB/dev/assets/Termex/releases/Termex-6.4-28.*`. IPA SHA-256 `272bbf3ed5ec4175a5ab3e7a0b89ade2faf032a691e787e01b0455dd65d8020c`. The [single candidate receipt](/Users/bolyki/dev/records/Termex/corrective-6.4/CANDIDATE.md) records archive metadata, OpenSSH direct and jump, changed-pin rejection, failed-file and failed-delete preservation, StoreKit Buy and Restore, vendor 321/321 and scoped Xcode. The final keyboard repair passed three affected UI checks. Build 27 has an empty `AWAITING_UPLOAD` reservation and no processed build. The archive worktree at `/Volumes/4TB/dev/work/worktrees/Termex/december-64-replacement` retains the exact frozen source.

Standing production authority covers this candidate's submission and automatic release. The signed-device sandbox check is blocked. The reachable iPhone contains the owner's public Termex 6.2 (25) installation. The iPad is paired and has no trusted CoreDevice connection. A paired test device is requested in the [digest](/Users/bolyki/dev/planner/digest/inbox/2026-12-01-termex-sandbox-device.md). The overnight slot is authorised for W04 and W05 while the persistent Goal stays paused. The [review implementation record](/Users/bolyki/dev/records/Termex/plan-review-2026-12/implementation/STATUS.md) carries the exact progress and remaining evidence.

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
- M2 still needs signed-device Apple sandbox, App Review and public readback of build 28.
- W04 upload-staging reclamation passed its existing Xcode gate and was integrated at `9c028b0`. W05's live tmux and authentication witness is next in this slot. The operator-quality work and M4 native design adoption are tracked in the review implementation record.
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.

## 5. Next 3 actions
1. Finish W05's reviewed disposable OpenSSH/tmux fixture and retain the authenticated readiness and interruption-cleanup witness. Keep the new product milestone parked.
2. When a paired test iPhone or iPad is available, verify Apple sandbox Full Access, the seven-day trial and Restore from the frozen 6.4 source. Preserve existing installations and add evidence to the candidate receipt. Route any actual account or device prompt through the digest.
3. After the signed-device check passes, recheck the exact attached build and `AFTER_APPROVAL` with the `magrathean-recovery` profile. Submit under Production autopilot and verify the Apple review state or public 6.4 listing.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- December corrective release: one bounded in-session Codex worker at a time and one fresh-context correctness review on the frozen change. Use the host build and simulator gates.
- Release policy: no GitHub Releases (G, 25 Nov 2026). Follow Production autopilot in AGENTS.md for the approved corrective 6.4 replacement. Preserve the old `v6.4` tag as the source marker for held build 27.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
