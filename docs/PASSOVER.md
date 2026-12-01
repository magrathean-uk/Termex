# Termex passover

Pick-up file for a fresh chat. Rewrite sections 3-5 at each milestone (State at most 40 lines). Decisions: `docs/DECISIONS.md`.

## 1. Open me
Continue in `/Users/bolyki/dev/source/Termex`. Read this file and `AGENTS.md`, verify with `git status -sb`, resume the approved target. No new permission is needed at a phase transition.

## 2. Goal
- Goal: prepare a corrective 6.4 candidate for the Termex iOS SSH client. 6.3 (26) was last verified live. Keep SSH fixes #55 and #56.
- Done when: the replacement protects saved routes, local download destinations and credentials on failed deletion, and has a single receipt for the real-peer, StoreKit, vendor and scoped Xcode checks plus the signed archive and IPA.
- Non-goals: new features without G's word.
## 3. State
| Branch | Merged | Pushed | Notes |
|---|---|---|---|
| main | n/a | yes at restart | Source baseline `18c0b71`. The existing `v6.4` tag at `4fab435` identifies held build 27. SSH fixes #55 and #56 merged at `4efb086`. |

App Store: 6.3 (26) READY_FOR_SALE (D56). ASC read route: `asc ... --profile magrathean-recovery`. App Store text for 6.4: marketing/app-store/v6.4/metadata (what's new and review notes new; other fields copied from 6.3).

**6.4 (27) held. The upload and submission request is retired (D68).** The retained archive and IPA document the old build. Its gate exited 1, with three failing StoreKit cases, a vendor suite that did not build, and missing live SSH coverage. The replacement requires fresh evidence. Packet: `/Users/bolyki/dev/records/Termex/plan-review-2026-12/`.

The 1 December production grant in D69 covers submission and automatic release for the qualified replacement. The persistent Codex Goal is active. App Store Connect showed 6.3 (26) distributed and no build or upload record for 28. Build 27 has an `AWAITING_UPLOAD` record with no processed build. Candidate branch `fix/december-64-replacement` includes the three corrective safety changes, the disposable OpenSSH gate, local StoreKit qualification and the restored vendor test suite. Evidence and the worker ledger are under `/Users/bolyki/dev/records/Termex/corrective-6.4/`.

Deferred (not blocking): 6.4: #56 review finding 1 (pending child channels accumulate on a kept transport when a peer answers keepalives but never confirms opens), #56 finding 2 jump-host remainder (black-holed proxy route waits for the jump host's CHANNEL_CLOSE reply; bounded by its keepalive), testLateStartedProbeKeepsItsWindow wall-clock sensitive under heavy load, #55 value-type agent providers report active forwards inactive and leave closed connections pooled, #55 wire-test teardown/activation timeout, #55 lens lows (duplicated gate predicate), #56 exec timeout is a whole-command deadline. 6.3: session-engine mediums 7-9 of review-63-session-engine and 6-9 of check-63-session-engine, blocker 3 and the SSHCore half of blocker 2 (D49); #33 implicit default identity displacing a selected key (pre-existing), SshConfig negated Host patterns, IdentityFile not accumulated across blocks, library-default HostKeyAlgorithms pinning; #48 Alt+emoji Backspace, production toolbar call untested, kitty report-all CSI-u in line mode; #51 500 ms loopback timing low; data-maintenance import-event store filter (D34); keeping the Add Server draft across the paywall (D31).

Quick gate: the touched package's `swift test` and the touched TermexTests classes (`-only-testing`) through slot; full gate once per merged batch. Long jobs: Bash run_in_background with a 2 h timeout (REPL background commands and worker shell commands die at 10 min). Use the simulator UDID, never a name, in xcodebuild destinations. Heavy slots can stay full for hours: workers write code and commit without running tests; the lead integrates the batch and runs one slot job.

Reviews keep finding (paste into every coding brief):
1. The fix lands on one path but not its sibling.
2. Cancellation, timeout and late-completion paths unhandled.
3. Case- or spelling-sensitive host, user or name matching.
4. Partial failure that loses data.
5. Tests that pass without the fix.
6. Ambiguous input treated as safe.
7. Duplicate ids trapping or dropped silently.

## 4. Open backlog
- Corrective 6.4 only. Work through W00-W03, then qualify the applicable W05-W10 checks in the restart packet. Later quality and design milestones remain deferred.
- Restore the marketing capture-fixture branch from the bundle if website screenshots are needed again.
- Provision a disposable independent OpenSSH peer for the required direct and jump routes.

## 5. Next 3 actions
1. Verify the corrected build 28 source. The app peer lane must connect with the production saved-profile resolver and known-host validator. Run commerce UI before the hosted StoreKit assertions on the same clean simulator.
2. Export the matching signed IPA offline and record the exact source SHA, digest, archive metadata and all lane results. The signed-device sandbox preflight found a locked iPhone and unavailable iPad connectivity. Device evidence is in the corrective record.
3. Submit the qualified replacement under Production autopilot and verify its App Store state. Record a concrete dependency in the Goal and passover if one remains.

## 6. Hard rules
- Push policy: no auto-deploy. The GitHub CI workflow is disabled manually (last run 22 Nov 2026) and stays so; nothing on GitHub that needs billing (bolyki-dev DEC-030). Gates run locally (package `swift test`, `Termex (Dev)` build).
- December corrective release: one bounded in-session Codex worker at a time and one fresh-context correctness review on the frozen change. Use the host build and simulator gates.
- Release policy: no GitHub Releases (G, 25 Nov 2026). Follow Production autopilot in AGENTS.md for the approved corrective 6.4 replacement. Preserve the old `v6.4` tag as the source marker for held build 27.
- External systems: App Store Connect.

## 7. Known issues
- The open issues in section 4.
