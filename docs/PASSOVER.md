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
| main | n/a | yes | 153f30e #45 configkit merged; 6.2 (25) in App Review |
| fix/63-file-browser | no | no | ec89110 #42 #43, review PASS; in verify run2 |
| fix/63-paywall-fix | no | no | stacked on fix/63-paywall: d16b2b1 #30 + review fixes (D29, D31 closed); in verify run2 |
| fix/63-connection | no | no | 9df49de #33, review PASS + M1 fold-in (D30); in verify run2 |
| fix/63-data-maintenance | no | no | 373cf04 #40 #27b, review fixes checked, residual accepted (D32, D34); in verify run2 if ready |
| fix/63-session-engine | no | no | WIP c7e86fa #26 #38; verify run2 finishes it; then codex2 Sol review |
| fix/63-import-trust | no | no | 65c6427 + review fix piece running (D33, claude-3); then targeted check + next verify |
| fix/63-sshcore-late-shell | no | no | de30ec0 #51, SSHCore 137 green; codex2 Sol xhigh review running |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
Running at 16:40 GMT (children of autopilot run 20261129T155740Z; may end with it): `63-verify/run2` (claude-3, queued for the single large agent slot held by trackex; brief re-pointed per D33), `63-import-trust-fix/run` (claude-3), `review-63-sshcore-late-shell/run` (codex2). A run with no `.done` exit 0 is re-sliced from its branch and result.md, never rerun unchanged.

| Wave | Task | Issues | Status |
|---|---|---|---|
| 1 | configkit | #45 | MERGED 153f30e |
| 1 | import-trust | #25 remainder, #41 | review BLOCK, fix piece running (D33) |
| 1 | session-engine | #26 #38 | verify run2 finishing; then codex2 Sol review (Tier A) |
| 1 | file-browser | #42 #43 | review PASS; merge after verify green |
| 1 | paywall | #30 | review fixed on fix/63-paywall-fix (D29, D31); merge after verify |
| 2 | connection | #33 (Tier A) | review PASS + M1 fold-in; merge after verify |
| 2 | data-maintenance | #40 #27b | review fixed, residual accepted (D34); merge after verify |
| 2 | sshcore late shell | #51 (Tier A) | green; codex2 Sol review running |
| 2 | line-mode toolbar | #48 (Tier A) | after session-engine merges |
| 2 | dup-id remainder | #27c (mechanical, D29) | after import-trust and connection merge |

Next: read 63-verify/result.md; merge file-browser once green; reviews for import-trust, session-engine (codex2 Sol), paywall (codex2); wave-2 results: second verify run over their test classes, reviews (#33 Claude Opus, #51 codex2 Sol, data-maintenance codex2); merges; #48; full gate once on the batch; 6.3 (26) bump and archive; ASC upload and submission wait for G's word.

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
1. Read 63-verify/result.md (run2); merge green reviewed branches (file-browser, paywall-fix, connection, data-maintenance) in one batch; session-engine to codex2 Sol review.
2. import-trust fix: targeted check (fix diff only), then the next verify run with session-engine leftovers; #51 review triage and merge (package-only, its own swift test is the gate).
3. #48 and #27c pieces; full gate once on the batch; 6.3 (26) bump and archive; ASC upload on G's word. Deferred list (DEC-050 mediums/lows): D29-D34 entries plus #55 (unscheduled, needs G to schedule).

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
