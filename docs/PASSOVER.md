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
| main | n/a | yes | df02877: 6.1 (24) plus the four reviewed `ai-review/*` fixes (d10bc55) and docs; GitHub Release v6.1 deleted, tag kept (D11) |

App Store: 6.2 (25) UPLOADED 28 Nov 2026 05:50 GMT from v6.2 (22e28f0) via release_to_asc.sh --skip-metadata-sync (key via op-cached; gate D24 green). ASC version 6.2 created (PREPARE_FOR_SUBMISSION, manual release), What's New, promo text and review notes set from marketing/app-store/v6.2; build 25 VALID and attached (export compliance: exempt, ITSAppUsesNonExemptEncryption false). SUBMITTED for App Review 28 Nov 05:55 GMT on G's word (D25, submission 7e4a104a): WAITING_FOR_REVIEW, manual release. After approval, releasing it needs G's word (or a Production autopilot section). Archive kept at /Volumes/4TB/dev/assets/Termex/releases/Termex-6.2-25.xcarchive; job notes in ~/dev/records/Termex/6.2/jobs/. Next: 6.3 = wave 2 (#25b #41 #45, #26 #38, #40 #27b, #30 #33 #42 #43) plus #48 #51. Before that, 6.1 was `READY_FOR_DISTRIBUTION` and downloadable (checked 25 Nov 2026 with `asc versions list --app 6759266993 --profile magrathean-recovery`; that keychain profile is the read route, the default `asc` profile points at a missing .p8). 6.1 has passed review and is released.

Next: build 6.3 = wave 2 (#25b #41 #45, #26 #38, #40 #27b, #30 #33 #42 #43) plus #48 #51 as sliced waves (DEC-048: pieces of about 30 minutes tagged `BOLYKI_JOB_SIZE=small`, longer ones `medium`, Xcode/simulator gate `large`); lean testing, one gate on the final commit; no ASC upload or submission without G's word. Handed to dev-autopilot by the herd, 29 Nov 2026.

PRs #34-#37 squash-merged 25 Nov 2026 (#37 tmux `~/` directory, #36 SFTP receive buffer, #35 download temp truncate with restart-from-0 guard, #34 unsafe SFTP entry names by Unicode scalar). No open PRs; main is the only branch. Each had a Codex Tier A review (#35 and #34 BLOCK then fixed, re-check PASS), full SSHCore suite green (88 tests), `Termex (Dev)` simulator build succeeded.
Full stop of 27 Nov 15:03 lifted 22:15 GMT: the herd sequences Termex again (DEC-046), one active project, one worker and one build at a time, never the `codex` account; report finishing or blocking to the herd in one message. 6.2 scope = wave 1 only (D19). Before that: release 6.2 (hardening, D12) RESUMED 27 Nov 07:00 GMT on G's word ("termex: resuem at a slot, and upload to asc."; D15). No Xcode build or simulator run until `hostload status` shows load under 24 and no TTS or porn waiter (herd, 27 Nov 14:51; tonight is the realistic slot). Load rule (G via herd, 27 Nov 14:50: "codex takes porn, codex(my codex), TTS takes priority. all others wait in line in peace."): until G says otherwise, at most ONE headless worker and one build at a time; before any launch read `hostload status` and do not launch while a TTS (taste-*, client-portal*) or porn job waits; everything through hostload, no prio- labels, no retry loops, no messages about slots. Reviews: OpenAI quota low (codex 2% to 1 Dec, codex2 ~20% to 29 Nov 08:26); Sol high, re-reviews scoped to fixed findings and new diff. Upload to ASC when the gate passes; no App Review submission (no Production autopilot section). Report progress to G in the lead chat; tell the herd once when the upload is done or blocked. Worktrees `$CLEAN_DEV_WORK/worktrees/Termex/62-<task>` on `fix/62-<task>` from 9ebc184; jobs `$CLEAN_DEV_WORK/jobs/Termex/62-<task>/run` (run-job outdir; brief.md, result.md); briefs mirrored in `~/dev/records/Termex/6.2/briefs/`; ledger `~/dev/records/Termex/6.2/runs.tsv`. Integrator: this lead chat.

| Wave | Task | Issues | Account / model | Status |
|---|---|---|---|---|
| 1 | archive-import (ImportPlan core) | #23 #25a #27a | claude-4 opus high | MERGED #49 a657e57 (27 Nov 23:50; five Codex rounds, PASS at dda9503; D16-D21); #23 closed, #25/#27 remainder in 6.3 |
| 1 | terminal-paste | #21 | claude-1 opus high | MERGED #50 ca42ac2 (28 Nov 00:10; five Codex rounds, PASS at 4a7e1d2; D16, D17); #21 closed, follow-up #48 |
| 1 | sshcore | #29 #32 | claude-4 opus high | MERGED #52 e648867 (28 Nov 01:40; three Codex rounds, PASS at 39bbc73); #29 #32 closed, follow-up #51 |
| 1 | transfer-engine | #39, resume check, persisted unsafe names | claude-4 opus high | MERGED #53 4d892f4 (28 Nov 03:27; three Codex rounds, PASS at 2759cbe); #39 closed |
| 1 | security-small | #24 #31 #44 | claude-4 opus high | MERGED #54 ed44829 (28 Nov 05:27; four Codex rounds, PASS at b08b962; D22, D23); #24 #31 #44 closed |
| 1 | release-script | #46 | codex terra high | merged 852a27b after Opus BLOCK then PASS; #46 closed |
| 2 | import-preview UI + known_hosts/ssh_config on ImportPlan | #25b #41 #45 | after archive-import | queued |
| 2 | session-engine | #26 #38 | | queued |
| 2 | data-maintenance | #40 #27b | | queued |
| 2 | connection + paywall + file browser | #33, #30, #42 #43 | | queued |

Each branch: three Sonnet lens checks by its author, then a Codex Sol xhigh review on the frozen commit (Claude Opus xhigh for codex-authored), then serial merge here. Then: version 6.2 (25), full gate, archive; ASC upload and submission wait for G's word to this chat (no Production autopilot section).
Uncommitted work in the main checkout: none.
Archived (bundle `$CLEAN_DEV_WORK/bundles/Termex/Termex-refs-2026-11-25.bundle`, mirrored in `~/dev/records/Termex/bundles/`): `marketing/site-capture-fixtures-20261116` (website screenshot capture fixes), `security-review` (2026-10-11 review doc).

## 4. Open backlog
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Follow-up from #34: a download queued before the fix with an unsafe name keeps its persisted destination (`TransferEngine` restores records as stored).
- Follow-up from #35: retrying a resumable download does not check that the remote file is unchanged since the partial was written (`downloadResumeOffset`; predates the PRs).
- Open GitHub issues, all valid on main d10bc55, none implemented (label `ai-review`):
  - #21 terminal paste: bracketed paste can be ended by pasted text; key sequences treated as pastes (high)
  - #23 archive import deletes existing Keychain secrets when the archive has none
  - #24 `LocalSecureStore.save` deletes the old secret before adding the new one
  - #25 archive and known_hosts imports silently replace trusted host keys
  - #26 `updateForwardStatus` can crash when a forward is removed during a status check
  - #27 duplicate model ids crash `Dictionary(uniqueKeysWithValues:)` in import and startup maintenance
  - #29 SFTP overwrite and editor save use a v3 RENAME that fails when the target exists
  - #30 free two-server limit bypassed via Tailnet import and Shared Servers
  - #31 diagnostics redaction misses common secret formats in exported transcripts
  - #32 `SSHClient` connection pool: concurrent connects and invalidation orphan or close the wrong connection
  - #33 agent forwarding toggle and default ignored unless ssh_config sets `ForwardAgent`
  - #38 terminal reconnect: stale connection task cleanup overwrites the new session's state
  - #39 `TransferEngine.runQueue` ignores cancellation, so pausing does not stop the queue
  - #40 `repairDanglingReferences` can clear references whose CloudKit records have not synced yet
  - #41 ProxyJump import can link to the wrong saved profile (user and port never narrow the match)
  - #42 remote file browser: swipe delete and Delete Selected have no confirmation
  - #43 remote file browser: rename and new folder accept names with `/` or `..`
  - #44 `ShellIntegrationInstaller` runs `eval` on the user-typed rc path
  - #45 ssh_config `Include` glob matches dotfiles and directories; a missing directory fails the import
  - #46 `release_to_asc.sh` deletes caller-supplied paths and exits 1 after success with `--ipa-path`
  - #47 low-severity review backlog (checklist)

## 5. Next 3 actions
1. Get G's word on 6.2 as a hardening release built from the open issues (#21, #23, #24, #25, #44 first; idea: one preview-then-apply import covering #23, #25, #27, #41).
2. Run `dev-autopilot disable termex` before starting work; fix branches one module each, about 500 changed lines, three Sonnet lens checks then Tier A review on the other provider.
3. Verify every fix locally before pushing (SSHCore `swift test`, `Termex (Dev)` build); hosted CI is off.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
