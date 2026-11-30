# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. 6.2 (25) live; 6.3 (26) in App Review; next release 6.4.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.
## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | 6.3 (26) bump on main; 827943c #27c, fc0a7a7 #48, 0d28cd1 #33, da0d1c3 #26 #38, 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45 |

App Store: 6.2 (25) READY_FOR_SALE. 6.3 (26) SUBMITTED for App Review 30 Nov 07:30 GMT (D54, submission 63104386, build 0b3e253c), state WAITING_FOR_REVIEW, manual release; releasing after approval needs G's word (no Production autopilot section). ASC read route: `asc ... --profile magrathean-recovery`. App Store text: marketing/app-store/v6.3/metadata.

6.3 release files: IPA and xcarchive on /Volumes/4TB/dev/assets/Termex/releases/ with an internal copy in ~/dev/records/Termex/6.3/release/ (the 4TB is away from 30 Nov; delete the internal xcarchive copy once it is back). Upload script: ~/dev/records/Termex/6.3/bin/release-upload.sh (uploads an existing IPA). Gate (D52): packages 15/74/6/139 green, TermexTests 517 with only the 3 StoreKitPurchaseTests already red in 6.2, 13 non-live UI green. Tag v6.3 on 46ad568.

All 6.3 issues merged and closed: #25 #26 #27 #30 #33 #38 #40 #41 #42 #43 #45 #48 #51. Worktree 63-verify (detached, warm derived data) kept for the next gate. Running: nothing.

Waiting on G:
1. Release 6.3 after Apple approves (manual release).
2. Add #55 (agent forwarding never requested) and #56 (child-open timeout drops other sessions) to 6.4? Recommended.

Deferred (6.3 review findings, not blocking): session-engine mediums 7-9 of review-63-session-engine and 6-9 of check-63-session-engine, blocker 3 and the SSHCore half of blocker 2 (D49); #33 implicit default identity displacing a selected key (pre-existing), SshConfig negated Host patterns, IdentityFile not accumulated across blocks, library-default HostKeyAlgorithms pinning; #48 Alt+emoji Backspace, production toolbar call untested, kitty report-all CSI-u in line mode; #51 500 ms loopback timing low; data-maintenance import-event store filter (D34); StoreKitPurchaseTests not binding on a fresh simulator (D52); keeping the Add Server draft across the paywall (D31).

Quick gate: the touched package's `swift test` and the touched TermexTests classes (`-only-testing`) through hostload; full gate once per merged batch (~/dev/records/Termex/6.3/bin/release-gate.sh <sha>). Long jobs: Bash run_in_background with a 2 h timeout (REPL background commands and worker shell commands die at 10 min). Use the simulator UDID, never a name, in xcodebuild destinations.

Reviews keep finding (paste into every coding brief):
1. The fix lands on one path but not its sibling.
2. Cancellation, timeout and late-completion paths unhandled.
3. Case- or spelling-sensitive host, user or name matching.
4. Partial failure that loses data.
5. Tests that pass without the fix.
6. Ambiguous input treated as safe.
7. Duplicate ids trapping or dropped silently.

## 4. Open backlog
- 6.3 code backlog: empty; 6.3 in App Review (section 3).
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Live VM matrix of run_full_feature_gate.sh needs the lab VMs (/Volumes/4TB/dev/lab/termex-vms missing; D24).

## 5. Next 3 actions
1. On G's word after Apple approves: release 6.3 in ASC (`asc` manual release of version 9bd40fbd).
2. On G's word: schedule #55 #56 (6.4).
3. When the 4TB is back: delete ~/dev/records/Termex/6.3/release/Termex-6.3-26.xcarchive.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.