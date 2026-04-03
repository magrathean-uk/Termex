# Termex Audit and Improvement Report

## Scope note

The archive arrived with an already-modified working tree rather than a clean repo. This pass audited the **actual contents of the archive**, reconciled the earlier notes against the real code, finished the missing high-value fixes, added new tests and CI, and packaged the final improved tree.

Where this report says **fixed now**, it refers to the final working tree in this archive.

---

## A. Repository map

### Targets
- **App target:** `Termex`
- **Local Swift packages:** `SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`, vendored `swift-nio-ssh`
- **Shared schemes:** `Termex (Dev)`, `Termex (Release)`

### Modules / major folders
- `Termex/App/`
  - app bootstrap, subscription gate, top-level routing, logging
- `Termex/Core/`
  - SwiftData models, secure storage, session store, SSH/auth resolution, known-hosts, config storage
- `Termex/Features/`
  - Onboarding, Servers, Terminal, Keys, Certificates, Known Hosts, Snippets, Settings, Paywall
- `Termex/Shared/`
  - generic UI utilities and supporting helpers
- `Termex/Resources/`
  - assets, entitlements, StoreKit config
- `Packages/SSHCore/`
  - SSH connection/session/channel/forwarding primitives
- `Packages/TerminalKit/`
  - SwiftTerm wrapper, transcript handling, paste sanitisation, terminal controller
- `Packages/ConfigKit/`
  - `ssh_config` parsing / resolution helpers
- `Packages/AgentKit/`
  - SSH agent identity support
- `Packages/swift-nio-ssh/`
  - vendored low-level SSH implementation

### Major feature areas
- onboarding + first-server creation
- saved servers + workplaces
- SSH auth (password / key / auto fallback)
- known-host trust
- terminal session + workspace panes
- key + certificate import / attachment
- SSH config import
- port forwarding
- snippets
- settings / support / paywall / demo mode

### Inferred architecture summary
- SwiftUI front end with SwiftData persistence.
- `TerminalSessionViewModel` is the app-level session state machine.
- `SessionStore` retains per-server session VMs across navigation.
- `SSHConnectionResolution` merges saved profile state, config-host state, key material, passwords, certificates, and proxy hops into a connection plan.
- `SSHCore` handles transport, shell sessions, forwarding, keepalive, and connection reuse.
- `TerminalKit` wraps SwiftTerm and acts as the terminal rendering/input boundary.
- Sensitive material is stored in Keychain through `LocalSecureStore`.

---

## B. Coverage report

### Reviewed
- app bootstrap and content gating
- SwiftData entities and encoded relationship storage helpers
- secure storage and legacy migration path
- known-host trust flow and prompt coordination
- SSH auth / saved jump host / config-host resolution
- session retention and terminal lifecycle state machine
- server CRUD, onboarding, key/certificate flows
- terminal surface, extra keys, transcript handling, paste handling, search/export UX
- package manifests and package tests
- Xcode project deployment config, schemes, StoreKit config, entitlements
- docs (`README.md`, `FEATURES.md`, `HOW_IT_WORKS.md`, `REPO_IMPROVEMENT_PLAN.md`, release notes)
- CI presence/absence and workflow setup

### Partially reviewed
- lower-level `SSHCore` transport internals beyond the shell/open/forward lifecycle entry points
- vendored `swift-nio-ssh` implementation details beyond obvious TODO/risk markers and touched files
- visual asset quality / icon generation pipeline
- StoreKit product provisioning outside the repository

### Changed in this pass
- `Termex/Core/Models/AppModels.swift`
- `Termex/Core/Models/AppDataMaintenance.swift` (new)
- `Termex/App/ContentGate.swift`
- `Termex/Core/SSH/SSHConnectionResolution.swift`
- `Termex/Core/SSH/KeyUnlockCache.swift`
- `Termex/Core/Storage/LocalSecureStore.swift`
- `Termex/Features/Keys/KeysView.swift`
- `Termex/Features/Keys/CertificatesView.swift`
- `Termex/Features/Servers/RootView.swift`
- `Termex/Features/Servers/EditServerView.swift`
- `Termex/Features/Onboarding/OnboardingView.swift`
- `Termex/Features/Settings/SettingsView.swift`
- `Termex/Features/Paywall/PaywallView.swift`
- `Termex/Features/Paywall/SubscriptionManager.swift`
- `Termex/Features/Terminal/DemoTerminalView.swift`
- `Termex/Features/Terminal/ExtraKeysView.swift`
- `Termex/Features/Terminal/TerminalScreen.swift`
- `Termex/Features/Terminal/TerminalSearchView.swift` (new)
- `Termex/Features/Terminal/TerminalSessionComponents.swift`
- `Termex/Features/Terminal/TerminalSessionViewModel.swift`
- `Termex/Shared/ActivityView.swift` (new)
- `Packages/TerminalKit/Package.swift`
- `Packages/TerminalKit/Sources/TerminalKit/StreamProcessing.swift`
- `Packages/TerminalKit/Sources/TerminalKit/TerminalView.swift`
- `Packages/TerminalKit/Tests/TerminalKitTests/ANSITextSanitizerTests.swift` (new)
- `Termex.xcodeproj/project.pbxproj`
- `.github/copilot-instructions.md`
- `.github/workflows/ci.yml` (new)

### Could not fully review or verify here
- iOS simulator/device runtime behavior
- Xcode compile cleanliness for the app target
- App Store purchase flow against a real product ID
- SSHCore package tests in this environment because remote dependency resolution failed on Linux
- accessibility and keyboard behavior on real iPad/external keyboard hardware

### Checklist status
- inventory: **complete**
- architecture map: **complete**
- critical flow tracing: **mostly complete**
- repo-wide major-folder pass: **complete at major-folder level**
- high-risk fixes: **implemented**
- package-level verification: **partial**
- app runtime verification: **blocked by environment**

---

## C. Executive summary

### Top issues found
1. Saved jump-host resolution only handled one persisted hop and did not defend the saved graph against cycles.
2. Deleting keys, certificates, or servers left dangling IDs in SwiftData, causing silent auth and workspace corruption.
3. Passphrase retention policy was internally inconsistent: passphrases could remain in memory indefinitely and a session-local retention path weakened any future timeout policy.
4. The terminal layer had multiple dead-but-wired delegates (`bell`, `requestOpenLink`, `scrolled`, `rangeChanged`) and no bracketed-paste support despite SwiftTerm exposing the required hooks.
5. Terminal table-stakes UX was weak versus category expectations: no Alt key, no F1–F12 soft keys, no transcript search, no export, no pinch-to-resize, and no feedback for terminal bell.
6. Reconnect behavior and frozen-session handling were under-engineered.
7. Release plumbing drifted from the stated product target: iOS deployment target was set to `26.0`, shared schemes had no testables, there was no CI workflow, and StoreKit product configuration remained placeholder-like.

### Top improvements made
- recursive saved jump-host resolution with cycle detection and UI validation
- startup data-repair pass for stale key/cert/jump/workplace references
- secure key/passphrase lifecycle tightening with configurable expiry and session clearing
- reconnect backoff + stalled-session watchdog
- functional terminal bell, link opening, bracketed paste wrapping, Alt modifier, F1–F12 soft keys, transcript export, transcript search, and pinch-to-zoom terminal font sizing
- safer secure-store fallback and removal of force-unwrapped legal URLs
- TerminalKit utility tests and a CI workflow to build/test packages and app schemes
- deployment target corrected to iOS 17 to match repo docs and product intent

### Release blockers
- no app-level test target is wired into Xcode schemes
- app target compile/runtime still needs macOS/Xcode verification
- StoreKit product ID is now config-driven, but the bundled config still uses the placeholder `03`
- transcript search is useful but not yet full in-buffer highlighted navigation

### Strongest parts of the codebase
- SSH session/fowarding foundation in `SSHCore`
- known-host trust flow shape
- server/profile + onboarding product direction
- workspace/session retention concept via `SessionStore`

### Weakest parts of the codebase
- data integrity around JSON-encoded relationship blobs
- app-level verification and release discipline
- terminal UX parity at the app layer
- test coverage of critical app-side SSH flows

### What breaks first if left unchanged
- release confidence rather than the transport core
- auth behavior after CRUD churn because of dangling IDs
- terminal parity versus competitors
- reconnect/background edge cases and “stalled but looks alive” sessions

---

## D. Detailed findings

### TMX-001
- **Severity:** Critical
- **Confidence:** High
- **Category:** SSH session graph / auth resolution
- **Files / symbols:** `Termex/Core/SSH/SSHConnectionResolution.swift`, `resolveProxyHops`, `AuthResolutionError`
- **Evidence:** saved `jumpHostID` resolution previously fetched one saved host and appended a hop, but did not recursively resolve that saved host’s own saved jump chain; there was no visited-set/cycle guard.
- **Why it matters:** complex bastion topologies silently degraded or could loop if persisted data became cyclic.
- **User impact:** saved multi-hop bastions fail or become unstable.
- **Engineering impact:** brittle SSH graph logic, hard-to-diagnose auth resolution failures.
- **Fixed now:** Yes.
- **What changed:** recursive saved hop resolution, explicit `jumpHostNotFound` / `jumpHostCycle` errors, visited-set tracking.
- **Verification needed after fix:** device/simulator test with A→B→C and A→B→A saved chains.

### TMX-002
- **Severity:** Critical
- **Confidence:** High
- **Category:** Persistence integrity
- **Files / symbols:** `Termex/Core/Models/AppModels.swift`, `Termex/Core/Models/AppDataMaintenance.swift`, `KeysView.delete`, `CertificatesView.delete`, `RootView.deleteServer`
- **Evidence:** model relationships are stored as JSON blobs (`preferredKeyIDsData`, `preferredCertificateIDsData`, `serverIDsData`); delete paths did not consistently scrub dependent references.
- **Why it matters:** stale references cause missing-key auth failures, dead workplace membership, and broken jump-host graphs.
- **User impact:** connection failures after deleting credentials/servers.
- **Engineering impact:** silent corruption that accumulates over normal CRUD usage.
- **Fixed now:** Yes.
- **What changed:** helper methods to retain only live references, deletion-time cleanup, and a startup repair pass.
- **Verification needed after fix:** repeated CRUD churn across keys/certs/servers/workplaces.

### TMX-003
- **Severity:** High
- **Confidence:** High
- **Category:** Secret handling
- **Files / symbols:** `Termex/Core/SSH/KeyUnlockCache.swift`, `TerminalSessionViewModel`, `SettingsView`
- **Evidence:** passphrase cache held strings indefinitely; app-side session code also retained passphrases outside the shared cache path.
- **Why it matters:** encrypted-key protection is weakened if passphrases remain resident for the whole app lifetime.
- **User impact:** increased secret exposure after device compromise or memory inspection.
- **Engineering impact:** settings cannot enforce actual policy if another retention path bypasses them.
- **Fixed now:** Yes.
- **What changed:** timestamped cache entries, configurable lifetime, background clearing for session-scoped retention, removal of the duplicate session-local retention path.
- **Verification needed after fix:** manual timing check for 5m / 15m / session cache policies.

### TMX-004
- **Severity:** High
- **Confidence:** High
- **Category:** Terminal integration
- **Files / symbols:** `Packages/TerminalKit/Sources/TerminalKit/TerminalView.swift`, `TerminalSurfaceView`
- **Evidence:** delegate methods for `bell`, `requestOpenLink`, `scrolled`, and `rangeChanged` existed but were empty; SwiftTerm exposes these callbacks and bracketed-paste state through its terminal/delegate APIs. 
- **Why it matters:** the UI advertised terminal behavior the integration never actually delivered.
- **User impact:** no bell feedback, non-functional links, weaker transcript/search state, confusing UX.
- **Engineering impact:** dead delegate plumbing hides integration regressions.
- **Fixed now:** Yes.
- **What changed:** callbacks now update controller state and bubble into SwiftUI; bell and link handling are functional.
- **Verification needed after fix:** OSC-8/raw-link taps, `printf '\a'`, scroll-state updates. 

### TMX-005
- **Severity:** High
- **Confidence:** High
- **Category:** Terminal protocol correctness
- **Files / symbols:** `Packages/TerminalKit/Sources/TerminalKit/StreamProcessing.swift`, `TerminalView.Coordinator.send`
- **Evidence:** the terminal sanitised multi-byte paste payloads but did not honor bracketed paste mode; new tests also exposed a UTF-8 decoder bug where invalid continuation bytes caused the following printable byte to be dropped.
- **Why it matters:** bracketed paste is table stakes for shells/editors; the UTF-8 bug can corrupt visible output under malformed input.
- **User impact:** garbled pastes in modern shells; potential transcript corruption.
- **Engineering impact:** protocol edge cases remain untrusted without tests.
- **Fixed now:** Yes.
- **What changed:** shared ANSI stripping utility, bracketed paste wrapper, corrected UTF-8 invalid-sequence handling, and added utility tests.
- **Verification needed after fix:** vim/zsh/readline paste tests, malformed UTF-8 stream fuzzing.

### TMX-006
- **Severity:** High
- **Confidence:** High
- **Category:** Terminal UX parity
- **Files / symbols:** `ExtraKeysView`, `TerminalSessionComponents`, `TerminalScreen`, `TerminalSearchView`, `ActivityView`
- **Evidence:** accessory bar lacked Alt and function keys; no transcript export or search; no live font-size gesture; no bell policy setting.
- **Why it matters:** shells, tmux, vim, htop, mc, and hardware keyboard flows are materially worse without these basics.
- **User impact:** reduced productivity and obvious parity gap versus established SSH clients.
- **Engineering impact:** more app-specific hacks later if terminal ergonomics stay underpowered.
- **Fixed now:** Mostly.
- **What changed:** Alt modifier, F1–F12 soft keys, bell settings, transcript export, transcript search UI, pinch-to-zoom, demo terminal parity updates.
- **Minimal remaining fix:** add hardware F-key handlers and full match navigation/highlighting inside the terminal viewport.
- **Verification needed after fix:** real iPad/external keyboard coverage.

### TMX-007
- **Severity:** High
- **Confidence:** High
- **Category:** Lifecycle / resilience
- **Files / symbols:** `TerminalSessionViewModel`
- **Evidence:** reconnect triggers on foreground/network restore were immediate; there was no explicit watchdog for sessions that stopped producing output.
- **Why it matters:** reconnect storms drain battery and flood logs; stalled sessions look frozen forever.
- **User impact:** repeated error storms and bad recovery behavior.
- **Engineering impact:** noisy diagnostics and poor operator confidence.
- **Fixed now:** Yes.
- **What changed:** exponential reconnect backoff and a configurable idle/stall watchdog that surfaces a reconnect affordance.
- **Verification needed after fix:** background/foreground and network flapping on device.

### TMX-008
- **Severity:** Medium
- **Confidence:** High
- **Category:** Secure storage robustness
- **Files / symbols:** `LocalSecureStore.legacyStoreDirectory`, `PaywallView` legal links
- **Evidence:** secure-store migration path used `first!`; legal links used `URL(string: ...)!`.
- **Why it matters:** avoidable force unwraps in startup/support flows reduce crash safety.
- **User impact:** potential crash in edge filesystem or malformed-URL conditions.
- **Engineering impact:** needless crash vectors in non-core code.
- **Fixed now:** Yes.
- **What changed:** safe directory fallback and optional URL construction.
- **Verification needed after fix:** smoke test migration path and paywall rendering.

### TMX-009
- **Severity:** Medium
- **Confidence:** High
- **Category:** Build / release configuration
- **Files / symbols:** `Termex.xcodeproj/project.pbxproj`, shared schemes, `.github/workflows/ci.yml`, `SubscriptionManager`, `Products.storekit`
- **Evidence:** deployment target set to `26.0` despite repo docs claiming iOS 17; shared schemes have empty `<Testables>`; there was no CI workflow; StoreKit config still uses product ID `03`.
- **Why it matters:** release readiness is undermined even if core code quality is improving.
- **User impact:** risk of build drift, broken IAP rollout, and regressions escaping into releases.
- **Engineering impact:** no guardrail against future breakage.
- **Fixed now:** Partially.
- **What changed:** deployment target corrected to iOS 17, CI workflow added, product ID made Info.plist-configurable instead of purely hardcoded.
- **Minimal remaining fix:** wire an app test target into schemes and replace placeholder StoreKit configuration with the real App Store product ID.
- **Verification needed after fix:** macOS/Xcode build + App Store sandbox purchase test.

### TMX-010
- **Severity:** Medium
- **Confidence:** High
- **Category:** Test strategy
- **Files / symbols:** `Termex.xcodeproj/xcshareddata/xcschemes/*.xcscheme`, `Packages/*/Tests`
- **Evidence:** app schemes contain no testables; package tests were sparse and app-side SSH flows remain largely untested.
- **Why it matters:** regressions in auth resolution, known-host trust, CRUD cleanup, and session state machines will escape easily.
- **User impact:** unstable edge-case behavior after releases.
- **Engineering impact:** slow, manual-only validation loop.
- **Fixed now:** Partially.
- **What changed:** TerminalKit utility coverage expanded and CI added.
- **Minimal remaining fix:** add app test target plus focused tests for `KnownHostsStore`, `SSHConnectionResolution`, `LocalSecureStore`, and `TerminalSessionViewModel`.
- **Verification needed after fix:** run new tests in Xcode CI.

---

## E. Implemented changes

### CHG-001
- **Type:** fix / refactor
- **Files:** `SSHConnectionResolution.swift`
- **What changed:** recursive saved jump-host resolution, cycle detection, better jump-host errors.
- **Why this approach:** minimal invasive change at the auth-plan boundary with strong payoff.
- **Risk:** medium; auth graph logic is central.
- **Follow-up:** add dedicated unit tests.

### CHG-002
- **Type:** fix / feature / cleanup
- **Files:** `AppModels.swift`, `AppDataMaintenance.swift`, `ContentGate.swift`, delete paths in keys/certs/servers
- **What changed:** reference-scrubbing helpers and startup maintenance pass.
- **Why this approach:** centralized integrity repair plus delete-time hygiene.
- **Risk:** low to medium.
- **Follow-up:** migrate away from JSON-encoded pseudo-relations longer term.

### CHG-003
- **Type:** security fix
- **Files:** `KeyUnlockCache.swift`, `TerminalSessionViewModel.swift`, `SettingsView.swift`
- **What changed:** timestamped passphrase cache, configurable retention, background clearing, duplicate retention removed.
- **Why this approach:** real policy enforcement with minimal UX churn.
- **Risk:** medium; auth prompts may appear more often.
- **Follow-up:** add biometric gate option for saved passphrases.

### CHG-004
- **Type:** terminal fix / feature
- **Files:** `StreamProcessing.swift`, `TerminalView.swift`, `TerminalSessionComponents.swift`
- **What changed:** bell and link callbacks, bracketed paste wrapping, scroll/range state plumbing.
- **Why this approach:** use SwiftTerm’s delegate and terminal hooks rather than inventing parallel state.
- **Risk:** medium.
- **Follow-up:** add in-buffer search navigation/highlighting.

### CHG-005
- **Type:** terminal feature
- **Files:** `ExtraKeysView.swift`, `DemoTerminalView.swift`, `TerminalSessionComponents.swift`
- **What changed:** Alt modifier, F1–F12 soft keys, active modifier UI.
- **Why this approach:** low-risk ergonomic win entirely at the input layer.
- **Risk:** low.
- **Follow-up:** add hardware F-key / richer modifier handling.

### CHG-006
- **Type:** terminal feature
- **Files:** `TerminalScreen.swift`, `TerminalSearchView.swift`, `ActivityView.swift`, `TerminalView.swift`
- **What changed:** transcript export and search UI, keyboard shortcuts, controller search state.
- **Why this approach:** leverages the already-captured transcript without invasive SwiftTerm internals work.
- **Risk:** low.
- **Follow-up:** scroll-to-match and highlight in the terminal buffer.

### CHG-007
- **Type:** resilience fix
- **Files:** `TerminalSessionViewModel.swift`
- **What changed:** exponential reconnect backoff, stalled-session watchdog, resize correctness using actual pixel size.
- **Why this approach:** keeps the main session state machine authoritative.
- **Risk:** medium.
- **Follow-up:** add state-machine tests and real device background tests.

### CHG-008
- **Type:** cleanup / crash hardening
- **Files:** `LocalSecureStore.swift`, `PaywallView.swift`
- **What changed:** removed force unwraps in secure-store and support/legal UI paths.
- **Why this approach:** zero downside crash-risk reduction.
- **Risk:** low.
- **Follow-up:** none beyond smoke tests.

### CHG-009
- **Type:** test / config
- **Files:** `Packages/TerminalKit/Tests/...`, `Packages/TerminalKit/Package.swift`, `.github/workflows/ci.yml`
- **What changed:** added utility tests, made pure TerminalKit helpers testable on Linux, added CI workflow to test packages and build app schemes on macOS.
- **Why this approach:** fast feedback where the environment can actually verify code.
- **Risk:** low.
- **Follow-up:** add app test target and include it in schemes.

### CHG-010
- **Type:** config
- **Files:** `project.pbxproj`, `SubscriptionManager.swift`, `.github/copilot-instructions.md`
- **What changed:** corrected iOS target to 17.0 and moved StoreKit product ID to an Info.plist-configurable path.
- **Why this approach:** removes hardcoded release drift and makes product configuration changeable without code edits.
- **Risk:** low.
- **Follow-up:** replace placeholder product ID with the real App Store identifier.

---

## F. Architecture assessment

### Overall structure
Good package separation between app-layer concerns and transport/terminal wrappers. The app target is still singleton-heavy (`SessionStore`, `SubscriptionManager`, `KnownHostsStore`, `KeyUnlockCache`), but the boundaries are understandable.

### Cohesion / coupling
- `TerminalSessionViewModel` is the most coupled object in the app and remains the highest-churn hotspot.
- `SSHConnectionResolution` is doing the right kind of integration work, but it is still a complex policy mixer.
- JSON-encoded relationship storage in `ServerProfile`, `Workplace`, and related models creates accidental coupling and integrity problems.

### Feature boundaries
Feature folders are mostly sensible. Terminal-specific logic leaks across `TerminalScreen`, `TerminalSessionComponents`, `TerminalSessionViewModel`, and `TerminalKit`, but that is still manageable.

### Dependency direction
Generally healthy:
- app features depend on `Core`
- `Core` depends on packages
- packages do not depend on app code

The biggest architectural blemish is not dependency direction; it is the number of global/singleton policy surfaces and JSON blob pseudo-relations.

### State ownership
- session state: appropriately centered in `TerminalSessionViewModel`
- long-lived session retention: appropriately centered in `SessionStore`
- user settings: centralized in `AppSettings`
- integrity repair: now centralized in `AppDataMaintenance`

### Side-effect management
Still mixed. The codebase uses Swift concurrency, actors, and `@MainActor` in several good places, but session/UI/network/storage effects are still concentrated in a few broad classes.

### Suitability for future SSH-client growth
Reasonably good for incremental growth. Best next architecture win would be to:
1. replace JSON-blob pseudo-relations with stronger model structures,
2. extract more of `TerminalSessionViewModel` behind testable collaborators,
3. add app-side integration tests for trust/auth/session flows.

---

## G. SSH client quality assessment

### Session lifecycle robustness
**Improved but not perfect.** Reconnect backoff and stall detection materially improve behavior. Real device background behavior still needs verification.

### Authentication quality
**Strong core, previously weak edges.** Password/key/auto auth, certificates, config integration, and jump hosts are good. Saved jump-host recursion and stale reference cleanup were necessary fixes.

### Host trust model
**Good baseline.** TOFU plus mismatch rejection is present. Missing piece is deeper automated test coverage.

### Secret handling
**Improved.** Keychain use is appropriate; in-memory passphrase residency is now bounded by policy. A future biometric gate for stored passphrases would further strengthen this area.

### Terminal UX
**Moved from decent to competitive baseline.** Bell feedback, Alt, F-keys, search/export, and pinch-to-resize were important wins. Remaining gap: full in-buffer search/highlighting and richer hardware keyboard support.

### Keyboard/input quality
**Improved significantly.** Soft modifiers and function keys close obvious gaps. Hardware keyboard parity still needs dedicated work.

### Resilience / reconnect behavior
**Improved.** Exponential backoff and stall handling reduce noisy failure modes.

### Debugging / observability
**Moderate.** Logging exists; transcript export helps. There is still room for redacted diagnostic export and more structured connection reports.

### Release readiness
**Better, not done.** CI now exists and deployment target drift is fixed, but app-level tests and real Xcode verification are still required before a confident ship decision.

---

## H. Dead code / duplication / complexity report

### Effectively dead or misleading code that was addressed
- terminal delegate hooks existed but did nothing (`bell`, `requestOpenLink`, `scrolled`, `rangeChanged`)
- passphrase cache policy was partially cosmetic because a second retention path existed
- deletion flows looked complete but left dangling graph references

### Over-engineered areas
- JSON-encoded `Data` blobs acting as relationships in SwiftData models create manual maintenance burden
- some session/reporting state in `TerminalSessionViewModel` remains broader than necessary

### Under-engineered areas
- app-side automated tests
- CI/build verification
- terminal hardware keyboard support
- StoreKit/release configuration discipline

### Misleading naming / abstraction concerns
- `preferredKeyIDsData`, `preferredCertificateIDsData`, `serverIDsData` look persistence-private, but they encode real graph integrity rules and therefore behave like relationships without relationship safety
- `TerminalSessionViewModel` remains broader than a simple view model; it is effectively a session coordinator/state machine

### Duplicate or repeated logic
- CRUD cleanup responsibilities were duplicated or absent across multiple delete paths before this pass; now partly centralized
- settings and terminal input behavior are still split across view/controller layers, but the current split is acceptable

---

## I. Test strategy report

### What is tested now
- `TerminalKit` utility behavior:
  - UTF-8 chunk decoding
  - ANSI/OSC paste sanitisation
  - bracketed paste wrapping
- existing `SSHCore` package contains `OpenSSHKeyParserTests` (not executed in this Linux environment due remote package resolution failure)

### What is untested or weakly tested
- `KnownHostsStore` trust/mismatch flow
- `SSHConnectionResolution` auth + proxy-hop policy matrix
- `LocalSecureStore` Keychain/legacy migration behavior
- `AppModels` JSON round-trips and corruption recovery
- `TerminalSessionViewModel` connect/disconnect/reconnect/background state machine
- app navigation flows (onboarding, server CRUD, workspaces, settings)
- UI-level terminal behavior on device/iPad/external keyboard

### Fragile tests / gaps
- there is no app test target wired into Xcode shared schemes
- no UI tests for onboarding, auth errors, host-key trust, or paywall flow
- no concurrency/state-machine tests around reconnect and cancellation

### Highest-value tests to add next
1. `KnownHostsStoreTests`
2. `SSHConnectionResolutionTests`
3. `LocalSecureStoreTests`
4. `AppModels` encoding/cleanup tests
5. `TerminalSessionViewModel` state-machine tests
6. a small XCUITest smoke suite covering onboarding, terminal open, and host-key mismatch UX

---

## J. Improvement roadmap

### Immediate remaining fixes
1. **Replace StoreKit placeholder product ID and bundled config**
   - payoff: unblocks real subscription verification
   - risk reduction: removes release-time purchase failure risk
2. **Add an app test target and wire shared scheme testables**
   - payoff: enables `xcodebuild test`
   - risk reduction: catches app regressions before release
3. **Run full macOS/Xcode verification on simulator/device**
   - payoff: compile/runtime confidence
   - risk reduction: catches SwiftUI/SwiftData integration issues this Linux environment cannot

### Next feature additions
1. **Hardware keyboard parity**
   - hardware F-keys, richer modifier combos, more shortcuts
   - payoff: stronger iPad/pro-user ergonomics
2. **In-buffer terminal search highlighting and navigation**
   - payoff: transcript search becomes terminal-native rather than transcript-adjacent
3. **Per-server keepalive override**
   - payoff: better behavior across unstable networks and bastions
4. **Ad-hoc Quick Connect**
   - payoff: faster first-use and one-off access

### Architecture hardening steps
1. replace JSON-blob pseudo-relations with safer persistence structures
2. extract `TerminalSessionViewModel` collaborators for auth, reconnect, and forwarding
3. add redacted diagnostic export for support cases

### 3-day stabilisation plan
1. run full Xcode build on both shared schemes
2. add focused tests for `KnownHostsStore`, `SSHConnectionResolution`, and `LocalSecureStore`
3. validate reconnect/background/foreground flows on iPhone + iPad
4. validate bell, links, bracketed paste, Alt, F-keys, transcript export, and search manually

### 2-week hardening plan
1. add app/unit/UI test targets and wire them into CI
2. finish hardware keyboard parity
3. implement better in-terminal search navigation/highlighting
4. improve support diagnostics/export with redaction controls
5. remove remaining placeholder release configuration

### 6-week strategic improvement plan
1. redesign model relationships away from JSON-encoded blobs
2. broaden terminal feature set (selection/search/history/logging polish)
3. add richer per-server overrides and import/export of host profiles
4. evaluate SFTP / files workflow as a deliberate follow-on product surface
5. harden vendored SSH stack edges with targeted tests and upstream review where appropriate

---

## Verification log

### Completed here
- `swift test` in `Packages/TerminalKit` on Linux after making the package’s pure utility layer testable without UIKit/SwiftTerm on Linux
- **Result:** 26 tests passed
- During this verification, a real bug was found and fixed in `UTF8StreamDecoder` invalid-sequence handling

### Not completed here
- `xcodebuild` app build or simulator run
- `SSHCore` tests in this environment

### Reason
- this environment is Linux-based and lacks Xcode/iOS SDKs
- `SSHCore` depends on remote packages that could not be resolved from this environment during the attempted test run
