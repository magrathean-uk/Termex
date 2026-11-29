# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. Current release target 6.1 (build 24), prepared for the App Store on 19 Nov 2026; tag `v6.1` is on cce58c1.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.

## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | fc0a7a7 #48, 0d28cd1 #33, da0d1c3 #26 #38, 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45; 6.2 (25) in App Review |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
Running: nothing (autopilot run 20261129T185825Z ended 21:2x GMT; lead verify run4 green: connection 23, line-mode 77). Launch long jobs with Bash run_in_background and timeout 7200000 (REPL `# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. Current release target 6.1 (build 24), prepared for the App Store on 19 Nov 2026; tag `v6.1` is on cce58c1.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.

## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | fc0a7a7 #48, 0d28cd1 #33, da0d1c3 #26 #38, 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45; 6.2 (25) in App Review |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
 background commands and worker shell commands die at 10 min; put this in worker briefs). Use the simulator UDID, never a name, in xcodebuild destinations (duplicate names broke run3).

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. Current release target 6.1 (build 24), prepared for the App Store on 19 Nov 2026; tag `v6.1` is on cce58c1.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.

## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | da0d1c3 #26 #38, 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45; 6.2 (25) in App Review |
| fix/63-connection | no | no | 6a32e30 #33: ConfigKit 15 green; last check closed by lead (D47); merges on green lead Xcode run (63-lead-verify/run3) |
| fix/63-line-mode | no | no | 22a602e #48 after D43/D46 rounds; merges on green lead Xcode run (63-lead-verify/run3), no more checks |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
 background commands and worker shell commands die at 10 min; put this in worker briefs).

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. Current release target 6.1 (build 24), prepared for the App Store on 19 Nov 2026; tag `v6.1` is on cce58c1.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.

## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45; 6.2 (25) in App Review |
| fix/63-connection | no | no | 6a32e30 #33: ConfigKit 15 green; last check closed by lead (D47); merges on green lead Xcode run (63-lead-verify/run3) |
| fix/63-session-engine | no | no | 35b8400 review blockers fixed; check BLOCK (D48); last fix round 63-session-engine-fix2 (claude-2) running, runs its own Xcode classes; then lead decides, no more checks |
| fix/63-line-mode | no | no | 22a602e #48 after D43/D46 rounds; merges on green lead Xcode run (63-lead-verify/run3), no more checks |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
 background commands and worker shell commands die at 10 min; put this in worker briefs).
Deferred (6.3 review findings, not blocking): session-engine mediums 7-9 of review-63-session-engine and 6-9 of check-63-session-engine unless fix2 closes them; #33 implicit default identity displacing a selected key (pre-existing), SshConfig negated Host patterns, IdentityFile not accumulated across blocks, library-default HostKeyAlgorithms pinning; #48 Alt+emoji Backspace, production toolbar call untested, kitty report-all CSI-u in line mode.

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. Current release target 6.1 (build 24), prepared for the App Store on 19 Nov 2026; tag `v6.1` is on cce58c1.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.

## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45; 6.2 (25) in App Review |
| fix/63-connection | no | no | 9df49de #33, review PASS; verify RED; fix piece 63-connection-fix2 (claude-4) running |
| fix/63-session-engine | no | no | c7e86fa #26 #38 GREEN (47 tests); review BLOCK 6 blockers (D42), fix piece running |
| fix/63-line-mode | no | no | #48 (Tier A) from fefebd5; claude-2 opus high running (63-line-mode) |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
 command that moves to the background dies at 10 min.

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. Current release target 6.1 (build 24), prepared for the App Store on 19 Nov 2026; tag `v6.1` is on cce58c1.
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.

## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45; 6.2 (25) in App Review |
| fix/63-connection | no | no | 9df49de #33, review PASS; verify RED; fix piece 63-connection-fix2 (claude-4) running |
| fix/63-session-engine | no | no | c7e86fa #26 #38 GREEN (47 tests); codex2 Sol review running (review-63-session-engine) |
| fix/63-line-mode | no | no | #48 (Tier A) from fefebd5; claude-2 opus high running (63-line-mode) |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
 command that moves to the background dies at 10 min.

| Wave | Task | Issues | Status |
|---|---|---|---|
| 1 | configkit | #45 | MERGED 153f30e |
| 1 | import-trust | #25 remainder, #41 | MERGED 413304c, closed |
| 1 | session-engine | #26 #38 | MERGED da0d1c3, closed |
| 1 | file-browser | #42 #43 | MERGED 3ee3445, closed |
| 1 | paywall | #30 | MERGED 710a5b5, closed |
| 2 | connection | #33 (Tier A) | MERGED 0d28cd1, closed |
| 2 | data-maintenance | #40 #27b | MERGED 439bf63, #40 closed |
| 2 | sshcore late shell | #51 (Tier A) | MERGED f214ca2, closed |
| 2 | line-mode toolbar | #48 (Tier A) | MERGED fc0a7a7, closed |
| 2 | dup-id remainder | #27c (mechanical, D29) | after import-trust and connection merge |
| - | #55, #56 | filed from reviews | unscheduled: need G to add to 6.3 (D38) |

Next: #27c mechanical piece (Dictionary(uniqueKeysWithValues:) sites in the #27 comment; check the line numbers against main first), then one full gate on the merged batch (packages, TermexTests, non-live UI; EditServerView took #30 and #41 without a joint build), 6.3 (26) bump and archive; ASC upload/submission wait for G.

Quick gate: the touched package's `swift test` and the touched TermexTests classes (`-only-testing`) through hostload; full gate once per merged batch (~/dev/records/Termex/6.2/bin/release-gate.sh pattern).

Reviews keep finding (paste into every coding brief):
1. The fix lands on one path but not its sibling.
2. Cancellation, timeout and late-completion paths unhandled.
3. Case- or spelling-sensitive host, user or name matching.
4. Partial failure that loses data.
5. Tests that pass without the fix.
6. Ambiguous input treated as safe.
7. Duplicate ids trapping or dropped silently.

## 4. Open backlog
- 6.3 issues: #25 (remainder), #26, #27 (remainder), #30, #33, #38, #40, #41, #42, #43, #48, #51 (#45 done); #47 lows only when trivial and in a file already changed.
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Live VM matrix of run_full_feature_gate.sh needs the lab VMs (/Volumes/4TB/dev/lab/termex-vms missing; D24).

## 5. Next 3 actions
1. #27c mechanical piece (sites in the #27 comment), small job, its classes in a lead Xcode run.
2. Full gate once on the merged batch (packages, whole TermexTests, non-live UI) through hostload, at night if possible.
3. 6.3 (26) bump and archive; ASC upload and submission on G's word.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
