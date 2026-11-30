# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: ship and maintain the Termex iOS SSH client. 6.3 (26) live (30 Nov, D56); next release 6.4 (27) = #56 + #55 (D57).
- Done when: `Termex (Dev)` builds and tests pass; package tests pass (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`); `./scripts/run_full_feature_gate.sh` passes.
- Non-goals: new features without G's word.
## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes | 6.3 (26) live (D56) |
| fix/64-batch | no | no | 6.4 integration (worktree /Volumes/4TB/dev/work/worktrees/Termex/64-batch): #56 fix2+fix3 and #55 fix merged clean onto 623c854, head 3b970f4 |

App Store: 6.3 (26) READY_FOR_SALE (D56). ASC read route: `asc ... --profile magrathean-recovery`. App Store text: marketing/app-store/v6.3/metadata.

6.4 (D57-D64): #56 (child-open timeout keeps a healthy shared transport; awaited liveness probe, Swift backstop from probe start, lock on SSHConnection.channel) and #55 (auth-agent-req@openssh.com on session/exec channels; pool key by agent-provider identity; vendored NIOSSH refuses inbound auth-agent-req on locally opened channels) both closed their Tier A review rounds (codex2 Sol xhigh; last checks PASS). Nothing compiled yet: the Mac's heavy slots were held by auditex-parity-f1 from 18:48. Running: lead test job /Volumes/4TB/dev/work/jobs/Termex/64-batch/check (run-job; slot waits up to 2 h; runs ~/dev/records/Termex/6.4/bin/check-branch.sh on the 64-batch worktree HEAD: filters SSHClientSharedTransportTimeoutTests|AgentForwardingRequestTests red with origin/main Sources, green at HEAD, then the full SSHCore suite; results in its log.txt, exit in .done). Ledger ~/dev/records/Termex/6.4/runs.tsv.

6.3 release files: IPA and xcarchive on /Volumes/4TB/dev/assets/Termex/releases/, IPA copy in ~/dev/records/Termex/6.3/release/. Upload script: ~/dev/records/Termex/6.3/bin/release-upload.sh. Gate script: ~/dev/records/Termex/6.3/bin/release-gate.sh <sha> (D52 baseline: packages 15/74/6/139 green, TermexTests 517 with only the 3 StoreKitPurchaseTests red, 13 non-live UI green). Worktree 63-verify (detached, warm derived data) kept for the next gate.

Waiting on G: 6.4 (27) upload and submission once archived (no Production autopilot section).

Deferred (not blocking): 6.4: #56 review finding 1 (pending child channels accumulate on a kept transport when a peer answers keepalives but never confirms opens), #56 finding 2 jump-host remainder (black-holed proxy route waits for the jump host's CHANNEL_CLOSE reply; bounded by its keepalive), testLateStartedProbeKeepsItsWindow wall-clock sensitive under heavy load, #55 value-type agent providers report active forwards inactive and leave closed connections pooled, #55 wire-test teardown/activation timeout, #55 lens lows (duplicated gate predicate), #55 live ssh-add -l check unverified (no lab fixture, D24), #56 exec timeout is a whole-command deadline. 6.3: session-engine mediums 7-9 of review-63-session-engine and 6-9 of check-63-session-engine, blocker 3 and the SSHCore half of blocker 2 (D49); #33 implicit default identity displacing a selected key (pre-existing), SshConfig negated Host patterns, IdentityFile not accumulated across blocks, library-default HostKeyAlgorithms pinning; #48 Alt+emoji Backspace, production toolbar call untested, kitty report-all CSI-u in line mode; #51 500 ms loopback timing low; data-maintenance import-event store filter (D34); StoreKitPurchaseTests not binding on a fresh simulator (D52); keeping the Add Server draft across the paywall (D31).

Quick gate: the touched package's `swift test` and the touched TermexTests classes (`-only-testing`) through slot; full gate once per merged batch. Long jobs: Bash run_in_background with a 2 h timeout (REPL background commands and worker shell commands die at 10 min). Use the simulator UDID, never a name, in xcodebuild destinations. Heavy slots full for long stretches: workers write code and commit without running tests; the lead runs one slot job per batch.

Reviews keep finding (paste into every coding brief):
1. The fix lands on one path but not its sibling.
2. Cancellation, timeout and late-completion paths unhandled.
3. Case- or spelling-sensitive host, user or name matching.
4. Partial failure that loses data.
5. Tests that pass without the fix.
6. Ambiguous input treated as safe.
7. Duplicate ids trapping or dropped silently.

## 4. Open backlog
- 6.4 (D57): #56 and #55 reviewed in fix/64-batch; tests, merge, gate, bump and archive remain.
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Live VM matrix of run_full_feature_gate.sh needs the lab VMs (/Volumes/4TB/dev/lab/termex-vms missing; D24).

## 5. Next 3 actions
Next: 6.4: read /Volumes/4TB/dev/work/jobs/Termex/64-batch/check (.done, log.txt); if green, merge fix/64-batch to main, close #55 #56, then batch gate, 6.4 (27) bump and archive; upload waits for G.
1. Batch test result: green (filters red at origin/main, green at HEAD, full SSHCore green) -> fast-forward main to fix/64-batch, push, close #55 and #56, remove the 64-* worktrees and branches. A compile or test failure -> one small fix job on claude-N (opus high) in a branch from fix/64-batch, then rerun only the failed part in a slot.
2. Batch gate (~/dev/records/Termex/6.3/bin/release-gate.sh <sha>) in a slot, after the merge.
3. Bump to 6.4 (27), archive and export with --skip-upload to /Volumes/4TB/dev/assets/Termex/releases/ and tag v6.4; App Store text under marketing/app-store/v6.4/metadata; upload and submission wait for G.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.