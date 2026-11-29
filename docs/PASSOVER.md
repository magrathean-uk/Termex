# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. Current release 6.2 (25) in App Review; next release 6.3 (26) from the 6.3 backlog.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.
## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | fc0a7a7 #48, 0d28cd1 #33, da0d1c3 #26 #38, 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45; 6.2 (25) in App Review |
| fix/63-dup-ids | no | no | 6041566 #27c: 8 Dictionary(uniqueKeysWithValues:) sites keep the first record (mechanical, lead); merges when the batch gate is green |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached, warm derived data); jobs `/Volumes/4TB/dev/work/jobs/Termex/<task>/`; briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout (REPL background commands and worker shell commands die at 10 min; put this in worker briefs). Use the simulator UDID, never a name, in xcodebuild destinations.

Running: batch gate `/Volumes/4TB/dev/work/jobs/Termex/63-gate/run` (script ~/dev/records/Termex/6.3/bin/release-gate.sh 6041566: four packages, whole TermexTests, 13 non-live UI tests in 63-verify; summary in 63-gate/summary.txt), started 21:41 GMT 29 Nov by autopilot run 20261129T213918Z.

| Wave | Task | Issues | Status |
|---|---|---|---|
| 1 | configkit, import-trust, session-engine, file-browser, paywall | #45 #25 #41 #26 #38 #42 #43 #30 | MERGED, closed |
| 2 | connection, data-maintenance, sshcore late shell, line-mode | #33 #40 #27b #51 #48 | MERGED, closed |
| 2 | dup-id remainder | #27c | 6041566, gate running |
| - | #55, #56 | filed from reviews | unscheduled: need G to add to 6.3 (D38) |

Quick gate: the touched package's `swift test` and the touched TermexTests classes (`-only-testing`) through hostload; full gate once per merged batch (~/dev/records/Termex/6.3/bin/release-gate.sh).

Deferred (6.3 review findings, not blocking): session-engine mediums 7-9 of review-63-session-engine and 6-9 of check-63-session-engine, blocker 3 and the SSHCore half of blocker 2 (D49); #33 implicit default identity displacing a selected key (pre-existing), SshConfig negated Host patterns, IdentityFile not accumulated across blocks, library-default HostKeyAlgorithms pinning; #48 Alt+emoji Backspace, production toolbar call untested, kitty report-all CSI-u in line mode; #51 500 ms loopback timing low; data-maintenance import-event store filter (D34).

Reviews keep finding (paste into every coding brief):
1. The fix lands on one path but not its sibling.
2. Cancellation, timeout and late-completion paths unhandled.
3. Case- or spelling-sensitive host, user or name matching.
4. Partial failure that loses data.
5. Tests that pass without the fix.
6. Ambiguous input treated as safe.
7. Duplicate ids trapping or dropped silently.

## 4. Open backlog
- 6.3: #27c (gate running), the batch full gate, the 6.3 (26) bump and archive. ASC upload and submission of 6.3 wait for G.
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Live VM matrix of run_full_feature_gate.sh needs the lab VMs (/Volumes/4TB/dev/lab/termex-vms missing; D24).

## 5. Next 3 actions
1. Read 63-gate/summary.txt; green: merge fix/63-dup-ids, close #27. Red: fix only the failing tests, rerun only those classes.
2. 6.3 (26) bump on main, then `scripts/release_to_asc.sh --skip-upload --skip-metadata-sync` archive to /Volumes/4TB/dev/assets/Termex/releases/.
3. G: release 6.2 after Apple approves; add #55 #56 to 6.3 or a 6.4?

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.