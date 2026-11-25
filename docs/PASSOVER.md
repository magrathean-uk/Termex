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
| main | n/a | yes | 6.1 (24), cce58c1 is tag v6.1 |
| ai-review/tmux-home-dir | no | yes | draft PR #37, tmux `~/` working directory fix |
| ai-review/sftp-buffer-compact | no | yes | draft PR #36 |
| ai-review/download-temp-truncate | no | yes | draft PR #35 |
| ai-review/sftp-entry-names | no | yes | draft PR #34 |

Running jobs: none. Uncommitted work: none.
Archived (bundle `$CLEAN_DEV_WORK/bundles/Termex/Termex-refs-2026-11-25.bundle`): `marketing/site-capture-fixtures-20261116` (website screenshot capture fixes), `security-review` (2026-10-11 review doc).

## 4. Open backlog
- Review and merge or close the four draft `ai-review/*` PRs (SFTP and tmux robustness fixes).
- App Store submission and review outcome for 6.1 (build 24).
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.

## 5. Next 3 actions
1. Triage the four draft PRs.
2. Check the 6.1 App Store review status.
3. Plan the next release scope with G.

## 6. Hard rules
- Push policy: main pushes run GitHub CI only; no auto-deploy.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- None recorded.
