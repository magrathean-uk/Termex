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
| fix/63-import-trust | no | no | 0bbd4f4 #25 remainder, afd756a #41, WIP 65c6427 (lens fixes, cap kill); tests unrun |
| fix/63-session-engine | no | no | WIP c7e86fa #26 #38 (+467/-27 with TerminalSessionEngineLifecycleTests), cap kill, unverified |
| fix/63-file-browser | no | no | 6b373d8 #42 #43 (codex2 terra), tests unrun; review running |
| fix/63-paywall | no | no | #30, claude-4 sonnet high, running |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. ASC read route: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26, D27). Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>` (review worktrees `review-63-<task>`); jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md, run-job outdirs run/ run2/ run3/; run/ of the first launch was killed by the shell tool's 10 min background cap: launch long jobs with Bash run_in_background and a 2 h timeout); briefs ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv.
Running at 14:55 GMT (children of autopilot run 20261129T123642Z; may end with it): paywall `jobs/Termex/63-paywall/run3` (claude-4, cap to about 16:10); review of file-browser `jobs/Termex/review-63-file-browser/run` (claude-2 opus xhigh, read-only, waiting for a medium slot). If either has no `.done` with exit 0, relaunch from its brief.md (paywall: re-slice from the branch).

| Wave | Task | Issues | Status |
|---|---|---|---|
| 1 | configkit | #45 | MERGED 153f30e, #45 closed (no review: 26 source lines covered by tests) |
| 1 | import-trust | #25 remainder, #41 | code done, unverified; needs verify then codex2 Sol review (Tier A) |
| 1 | session-engine | #26 #38 | WIP, unverified; needs verify (+ finish if red) then codex2 Sol review (Tier A) |
| 1 | file-browser | #42 #43 | code done, unverified; Claude review running |
| 1 | paywall | #30 | running |
| 2 | connection | #33 (Tier A) | queued |
| 2 | data-maintenance | #40 #27b | queued |
| 2 | line-mode toolbar | #48 (Tier A, after session-engine) | queued |
| 2 | sshcore late shell | #51 (Tier A, package-only: swift test) | queued |

Next: launch the D27 verify job (large) over import-trust, session-engine, file-browser (and paywall when done): one hostload xcode hold, each branch's focused classes, red on origin/main first; then codex2 Sol reviews of the Tier A branches, merges, wave 2 pieces (code and tests only, no Xcode), full gate once on the batch, bump to 6.3 (26), archive; ASC upload and submission wait for G's word.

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
1. Check paywall run3 and review-63-file-browser outdirs; relaunch whatever did not finish.
2. Verify job (D27) over the four unverified branches; fix pieces for red branches; codex2 Sol reviews for import-trust and session-engine; merge.
3. Wave 2 (#33, #40/#27b, #51; #48 after session-engine), then full gate, 6.3 (26) bump and archive; ASC upload on G's word.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
