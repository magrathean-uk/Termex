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
| fix/63-import-trust | no | no | 0bbd4f4 #25 remainder, afd756a #41, WIP 65c6427; in verify job |
| fix/63-session-engine | no | no | WIP c7e86fa #26 #38, lifecycle tests did not compile; verify job finishes it |
| fix/63-file-browser | no | no | ec89110 #42 #43, review PASS; in verify job |
| fix/63-paywall | no | no | 5745272 #30, focused tests green on author's sim (jobs/Termex/63-paywall/result.md); in verify job; needs review (substantive, not Tier A: Codex) |
| fix/63-connection | no | no | #33 codex2 terra, running (Tier A: Claude Opus review) |
| fix/63-data-maintenance | no | no | #40 #27b claude-2 opus, running |
| fix/63-sshcore-late-shell | no | no | #51 claude-4 opus, running (Tier A: codex2 Sol review) |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26-D28). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (verify worktree `63-verify`, detached; review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Long jobs: Bash run_in_background with a 2 h timeout.
Running since 16:01 GMT (children of autopilot run 20261129T155740Z; may end with it): `63-verify/run` (claude-3, 90 min cap after a large-slot wait), `63-connection/run` (codex2), `63-data-maintenance/run` (claude-2), `63-sshcore-late-shell/run` (claude-4). A run with no `.done` exit 0 is re-sliced from its branch and result.md, never rerun unchanged.

| Wave | Task | Issues | Status |
|---|---|---|---|
| 1 | configkit | #45 | MERGED 153f30e |
| 1 | import-trust | #25 remainder, #41 | verify running; then codex2 Sol review (Tier A) |
| 1 | session-engine | #26 #38 | verify job finishing; then codex2 Sol review (Tier A) |
| 1 | file-browser | #42 #43 | review PASS; merge after verify green |
| 1 | paywall | #30 | verify running; then Codex review |
| 2 | connection | #33 (Tier A) | running |
| 2 | data-maintenance | #40 #27b | running |
| 2 | sshcore late shell | #51 (Tier A) | running |
| 2 | line-mode toolbar | #48 (Tier A) | after session-engine merges |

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
1. Read 63-verify/result.md and the three wave-2 result.md files; re-slice any run without `.done` exit 0.
2. Merge file-browser; launch reviews (import-trust, session-engine, #51: codex2 Sol; #33: Claude Opus; paywall, data-maintenance: codex2); second verify run for wave 2; merge reviewed work.
3. #48 after session-engine; full gate on the batch; 6.3 (26) bump and archive; ASC upload on G's word.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
