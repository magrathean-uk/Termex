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
| main | n/a | yes | 6.3 (26) bump on main; 827943c #27c, fc0a7a7 #48, 0d28cd1 #33, da0d1c3 #26 #38, 413304c #25 #41, 439bf63 #40 #27b, 710a5b5 #30, 3ee3445 #42 #43, f214ca2 #51, 153f30e #45 |

App Store: 6.3 (26) READY_FOR_SALE (submitted 30 Nov 07:30 GMT, D54, submission 63104386, build 0b3e253c; auto release D55; live D56). ASC read route: `asc ... --profile magrathean-recovery`. App Store text: marketing/app-store/v6.3/metadata.

6.3 release files: IPA and xcarchive on /Volumes/4TB/dev/assets/Termex/releases/ IPA copy also in ~/dev/records/Termex/6.3/release/. Upload script: ~/dev/records/Termex/6.3/bin/release-upload.sh (uploads an existing IPA). Gate (D52): packages 15/74/6/139 green, TermexTests 517 with only the 3 StoreKitPurchaseTests already red in 6.2, 13 non-live UI green. Tag v6.3 on 46ad568.

All 6.3 issues merged and closed: #25 #26 #27 #30 #33 #38 #40 #41 #42 #43 #45 #48 #51. Worktree 63-verify (detached, warm derived data) kept for the next gate. Running: nothing.

Waiting on G:
1. Add #55 (agent forwarding never requested) and #56 (child-open timeout drops other sessions) to 6.4? Recommended.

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
- 6.4 (D57): #56 shared transport survives a child-open timeout; #55 send auth-agent-req@openssh.com. Both SSHCore/SSHClient.swift, Tier A.
- Release URL migration noted in commit 38d5b3d (next release).
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Live VM matrix of run_full_feature_gate.sh needs the lab VMs (/Volumes/4TB/dev/lab/termex-vms missing; D24).

## 5. Next 3 actions
Next: 6.4 (D57): #56, then #55, then batch gate and 6.4 (27) archive; upload waits for G.
1. #56 (fix/64-child-open-timeout, one worker, SSHCore): a child-channel open timeout must not invalidate a shared transport that is still healthy (other holders active, keepalive answering); only a transport-level failure reconnects. Test through the public openShell retry with two leases. Gate: `cd Packages/SSHCore && swift test` through hostload. Tier A review on the other provider, then merge and close.
2. #55 (fix/64-agent-forwarding, after #56 merges, same file): when forwardAgent is on and a provider exists, send `auth-agent-req@openssh.com` (want-reply false) on the session channel before pty-req/shell, and on exec channels; unit test that the request goes out only when enabled. Live `ssh-add -l` check only if the lab fixture is available; otherwise note it as unverified live. Tier A review on the other provider, then merge and close.
3. Batch gate (~/dev/records/Termex/6.3/bin/release-gate.sh <sha>), bump to 6.4 (27), archive and export with --skip-upload to /Volumes/4TB/dev/assets/Termex/releases/; upload and submission wait for G.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- Review (until 9 Dec 2026, `~/.agents/ROUTING.md` DEC-033): a substantive change gets three read-only Sonnet lens checks on its diff (caller breakage, failure paths, consistency) before the formal review; fan out reading and checking, not writing; one fix branch per module, about 500 changed lines. Tier A (auth, secrets, crypto, network) review on the other provider.
- Release policy: no GitHub Releases (G, 25 Nov 2026); releases go through `scripts/release_to_asc.sh`; tags are annotated `vX.Y.Z` on the shipping commit. Production autopilot: none.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.