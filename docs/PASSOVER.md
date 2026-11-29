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
| main | n/a | yes | c596618 plus docs: 6.2 (25) shipped to App Review |
| fix/63-import-trust | no | no | #25 pasted known_hosts remainder, #41; claude-4 opus high |
| fix/63-session-engine | no | no | #26 #38; claude-3 opus high |
| fix/63-file-browser | no | no | #42 #43; codex2 terra high |
| fix/63-configkit | no | no | #45; claude-2 sonnet (small) |

App Store: 6.2 (25) SUBMITTED for App Review 28 Nov 05:55 GMT (D25, submission 7e4a104a), manual release; releasing after approval needs G's word (no Production autopilot section). Archive /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; 6.2 records in ~/dev/records/Termex/6.2/. Read route for ASC: `asc ... --profile magrathean-recovery`.

6.3 (autopilot, D26): wave 1 launched 29 Nov 12:53 GMT. Worktrees `/Volumes/4TB/dev/work/worktrees/Termex/63-<task>`; jobs `/Volumes/4TB/dev/work/jobs/Termex/63-<task>/` (brief.md, result.md; run-job outdir `run/`); briefs mirrored in ~/dev/records/Termex/6.3/briefs/; ledger ~/dev/records/Termex/6.3/runs.tsv. Integrator: the autopilot lead. Per piece: focused tests through hostload; Tier A pieces (import-trust, session-engine) get a codex2 Sol high review before merge, file-browser a Claude Opus review, configkit a review of the merged commit; then one full gate (~/dev/records/Termex/6.2/bin/release-gate.sh pattern) on the merged batch.

| Wave | Task | Issues | Status |
|---|---|---|---|
| 1 | import-trust | #25 remainder, #41 | running |
| 1 | session-engine | #26 #38 | running |
| 1 | file-browser | #42 #43 | running |
| 1 | configkit | #45 | running |
| 2 | connection | #33 (Tier A) | queued |
| 2 | paywall | #30 | queued |
| 2 | data-maintenance | #40 #27b | queued |
| 2 | line-mode toolbar | #48 (Tier A, after session-engine) | queued |
| 2 | sshcore late shell | #51 (Tier A) | queued |

Next: merge wave 1 as reviews pass, launch wave 2 pieces as slots free, full gate on the batch, then 6.3 version bump and archive; ASC upload and submission wait for G's word.

Quick gate: the touched package's `swift test` and the touched TermexTests classes (`-only-testing`) through hostload; full gate once per merged batch.

Reviews keep finding (paste into every coding brief):
1. The fix lands on one path but not its sibling.
2. Cancellation, timeout and late-completion paths unhandled.
3. Case- or spelling-sensitive host, user or name matching.
4. Partial failure that loses data.
5. Tests that pass without the fix.
6. Ambiguous input treated as safe.
7. Duplicate ids trapping or dropped silently.

## 4. Open backlog
- 6.3 issues: #25 (remainder), #26, #27 (remainder), #30, #33, #38, #40, #41, #42, #43, #45, #48, #51; #47 lows only when trivial and in a file already changed.
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Live VM matrix of run_full_feature_gate.sh needs the lab VMs (/Volumes/4TB/dev/lab/termex-vms missing; D24).

## 5. Next 3 actions
1. Wait for wave 1 jobs (`.done` in each run/ outdir); review per D26; merge.
2. Launch wave 2 pieces (#33, #30, #40/#27b, #51; #48 after session-engine merges).
3. Full gate on the merged batch; bump to 6.3 (26) and archive; ASC upload on G's word.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
