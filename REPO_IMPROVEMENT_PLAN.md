# Repository Improvement Plan

## 1) Snapshot

- **Purpose:** A mobile SSH client providing terminal sessions, key/certificate management, port forwarding, and multi-terminal workspaces with subscription-gated access and a demo mode for product walkthroughs.
- **Key user journeys:**
  - First-run onboarding → create server profile → connect terminal
  - Import SSH keys/certificates → configure auth → open session
  - Set up port forwards (local/remote/dynamic SOCKS)
  - Multi-pane workspace with split terminals
  - Subscription purchase/restore via paywall
  - Demo mode walkthrough (no live network)
  - SSH config file import and host alias resolution
  - Snippet management and injection into active sessions
- **Build/run/test entry points (from docs):**
  ```
  # Build (Dev)
  xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
    -destination 'platform=iOS Simulator,name=MAIN' \
    -derivedDataPath /tmp/TermexDD build

  # Install + launch
  xcrun simctl install booted /tmp/TermexDD/Build/Products/Debug-iphonesimulator/Termex.app
  xcrun simctl launch booted com.magrathean.TermexApp

  # Build (Release)
  xcodebuild -project Termex.xcodeproj -scheme 'Termex (Release)' \
    -destination 'platform=iOS Simulator,name=MAIN' build

  # Package tests (only SSHCore has tests)
  xcodebuild -project Termex.xcodeproj -scheme SSHCore test
  ```

---

## 2) Top Risks (P0 Only)

- **Sensitive data retained in memory after disconnect.** `passphraseCache` and `cachedAuth` in the terminal session view model are never cleared on disconnect. Evidence: `Termex/Features/Terminal/TerminalScreen.swift` (lines ~81–96, disconnect at ~235). Failure mode: passphrase material persists in heap after session ends. Fix: clear all cached auth material in `disconnect()`.

- **Fire-and-forget disconnect tasks leak SSH sessions.** `disconnect()` spawns unstructured `Task {}` blocks to close sessions and stop forwards without awaiting completion. Evidence: `Termex/Features/Terminal/TerminalScreen.swift` (lines ~235–253). Failure mode: SSH connections remain open after view dismissal; network/resource leak. Fix: use structured concurrency or await cleanup before releasing the view model.

- **Circular strong reference in forwarding handler pair.** `GlueHandler.partner` properties create a strong retain cycle (`first.partner = second; second.partner = first`). Cleanup relies on `handlerRemoved()` which may not fire on error paths. Evidence: `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift` (lines ~236–248, 290). Failure mode: leaked NIO channel handler pairs on error. Fix: make `partner` reference `weak`.

- **No test targets in the main project.** Both Xcode schemes have empty `<Testables></Testables>`. Only one test file exists across all packages (`Packages/SSHCore/Tests/SSHCoreTests/OpenSSHKeyParserTests.swift` with 3 tests). Evidence: `Termex.xcodeproj/xcshareddata/xcschemes/`. Failure mode: regressions ship undetected. Fix: create test targets and add coverage for critical paths (auth, connection, host-key validation).

- **No CI pipeline.** No `.github/workflows/`, `Fastlane`, `Makefile`, or build scripts exist. Evidence: `.github/` contains only `copilot-instructions.md`. Failure mode: no automated build/test verification on commits. Fix: add a CI workflow that builds both schemes and runs package tests.

---

## 3) Prioritised Backlog

| Priority | Area | Problem / Symptom | Evidence | Proposed Change | Acceptance Criteria | Verification | Complexity |
|----------|------|-------------------|----------|-----------------|---------------------|--------------|------------|
| P0 | Security/Privacy | `passphraseCache`, `cachedAuth`, `cachedAgentProvider` not cleared on disconnect | `Termex/Features/Terminal/TerminalScreen.swift` lines ~81–96, ~235–253 | Zero all cached auth material in `disconnect()` | After disconnect, all auth properties are nil/empty | Unit test asserting nil state post-disconnect | S |
| P0 | Correctness | Fire-and-forget `Task {}` in `disconnect()` — SSH sessions leak | `TerminalScreen.swift` lines ~235–253 | Await session cleanup before returning, or use `TaskGroup` | No orphan SSH connections after view dismissal | Instrument with connection counter; verify zero active after disconnect | M |
| P0 | Correctness | `GlueHandler.partner` strong retain cycle in forwarding | `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift` lines ~236–248 | Make `partner` property `weak var` | No leaked handler pairs under error conditions | Leak detector / Instruments Allocations trace | S |
| P0 | Testing | No test targets in project; only 3 unit tests exist | `Termex.xcodeproj/xcshareddata/xcschemes/`, `Packages/SSHCore/Tests/` | Add test targets to Xcode project; wire into schemes | At minimum: SSHCore tests run in CI | `xcodebuild test` succeeds with >0 test cases | M |
| P0 | Build | No CI pipeline — no automated build or test verification | `.github/` has no `workflows/` directory | Add CI workflow: build Dev scheme + run package tests on push/PR | Green CI on default branch | Workflow runs and reports pass/fail | M |
| P0 | Correctness | `DemoTerminalView` missing `.onDisappear` — terminal controller never cleaned up | `Termex/Features/Terminal/DemoTerminalView.swift` lines ~55–58 | Add `.onDisappear` to release controller resources | Demo terminal view releases resources on dismiss | Manual test: navigate away, verify no retained controller in Instruments | S |
| P1 | Security/Privacy | `outputTask` uses `Task.detached` with `self` capture — potential use-after-free | `TerminalScreen.swift` lines ~123–226 | Use structured concurrency or weak capture of view model | No crash if view model deallocates during output streaming | Stress test: rapid connect/disconnect cycles | M |
| P1 | Correctness | `passphraseContinuation` not cleared on task cancellation | `TerminalScreen.swift` lines ~371–392 | Resume continuation with nil and set to nil in cancellation handler | No dangling continuation after cancel | Unit test: cancel mid-passphrase-prompt | S |
| P1 | Correctness | Workspace pane views lack stable identity — lifecycle callbacks fire for wrong instances | `Termex/Features/Terminal/TerminalWorkspaceView.swift` line ~91 | Add `.id()` modifier using server/pane identifier | Correct pane connects/disconnects on add/remove | Manual test: add/remove panes rapidly | S |
| P1 | Correctness | Forward handles cleared even when `stopForward` fails | `TerminalScreen.swift` lines ~343–358 | Only remove handles from `activeForwards` on successful stop | Failed forwards remain in active list for retry/cleanup | Unit test: mock failed stop, verify list unchanged | S |
| P1 | Security/Privacy | Unstructured `Task` in `HostKeyValidationDelegate.validateHostKey()` escapes actor isolation | `Packages/SSHCore/Sources/SSHCore/SSHClient.swift` line ~746 | Refactor to structured concurrency within actor boundary | No potential access to deallocated delegate state | Code review + concurrency sanitiser run | M |
| P1 | Correctness | `SSHConnection` class has no `deinit` — orphaned connections never clean up | `Packages/SSHCore/Sources/SSHCore/SSHClient.swift` line ~493 | Add `deinit` that cancels `keepAliveTask` and logs warning if still open | Orphaned connections detected in logs; keepAlive stopped | Instruments: verify no leaked EventLoopGroup references | S |
| P1 | Correctness | Force unwrap on `URL(string:)!` for hardcoded URLs | `Termex/Features/Paywall/PaywallView.swift` lines ~168, ~173 | Use `guard let url = URL(string:)` with fallback | No crash if URL string is malformed | Compile-time check; defensive nil handling | S |
| P1 | Correctness | Force unwrap `.first!` on application support directory | `Termex/Core/Storage/LocalSecureStore.swift` line ~9 | Use `guard let` with graceful error | No crash on sandboxed edge case | Unit test with mocked file manager | S |
| P1 | Accessibility | Zero accessibility labels, hints, or identifiers across all views | Searched entire `Termex/` directory — no `.accessibilityLabel` or `.accessibilityHint` found | Add accessibility modifiers to all interactive controls | VoiceOver can navigate all screens | Manual VoiceOver walkthrough of all features | L |
| P1 | Accessibility | No Dynamic Type support — hardcoded font sizes | `Termex/Features/Terminal/ExtraKeysView.swift` (`.font(.system(size: 14))`), `TerminalWorkspaceView.swift` (`.system(size: 32)`), `OnboardingView.swift` (`.system(size: 16)`) | Replace hardcoded sizes with `@ScaledMetric` or semantic fonts (`.body`, `.title`) | UI scales correctly with system text size changes | Test with accessibility inspector at all size categories | M |
| P1 | Accessibility | Hardcoded frame dimensions in onboarding | `Termex/Features/Onboarding/OnboardingView.swift` (`.frame(width: 88, height: 88)`, `.frame(width: 32, height: 32)`) | Use relative sizing or `@ScaledMetric` wrappers | Layout adapts to content size category | Visual check at largest accessibility size | S |
| P1 | Maintainability | `TerminalScreen.swift` is oversized (~900+ lines) with mixed concerns | `Termex/Features/Terminal/TerminalScreen.swift` | Extract connection logic, forward management, passphrase handling into separate types | View model under 400 lines; each extracted type independently testable | Code review + tests for extracted components | L |
| P1 | Build | Dependency `swift-subprocess` pinned to `main` branch — unstable for production | `Packages/TerminalKit/Package.swift`, `Package.resolved` (branch: `main`) | Pin to a tagged release or specific commit hash | Reproducible builds with locked dependency version | `swift package resolve` produces identical lockfile | S |
| P2 | Maintainability | `UserDefaults` keys are string literals scattered across files | `TermexApp.swift` (`"com.magrathean.Termex.demoMode"`), `ContentGate.swift` (`"hasCompletedOnboarding"`), `SettingsView.swift` (font/color/keepalive keys) | Centralise all keys in a single enum/struct | No string literal `UserDefaults` keys outside the constants file | Grep for `UserDefaults.standard` finds only constants-based access | M |
| P2 | Maintainability | No linting or formatting tool configured for main app | `Packages/swift-nio-ssh/.swiftformat` exists but nothing for `Termex/` or other packages | Add `.swiftformat` and/or `.swiftlint.yml` at repo root | Consistent code style enforced | Lint pass with zero violations (or baselined) | S |
| P2 | Correctness | `PortForwardingServer.close()` uses `try?` — channel reference not cleared on failure | `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift` lines ~173–211 | Reset `serverChannel` to nil regardless of close outcome | No stale channel references | Unit test: mock failed close, verify nil channel | S |
| P2 | Performance | Connection cache in `SSHClient` has no eviction policy | `Packages/SSHCore/Sources/SSHCore/SSHClient.swift` — `activeConnections` dictionary | Add TTL-based or LRU eviction for idle connections | Idle connections cleaned up after configurable timeout | Monitor `activeConnections.count` over time | M |
| P2 | Maintainability | 52+ force unwraps in vendored/local SSH protocol package | `Packages/swift-nio-ssh/Sources/` (parser, crypto, state machine, channel) | Audit and replace with safe alternatives where possible; document remaining intentional unwraps | Force unwrap count reduced; each remaining one has inline justification | Grep count + code review | L |
| P2 | Observability | Logging uses `os.Logger` but no structured log levels or categories beyond `Log.general` | `Termex/App/Log.swift` (14 lines, single logger) | Add per-subsystem loggers (ssh, storage, subscription, terminal) | Filterable logs by subsystem in Console.app | Filter test in Console.app | S |

---

## 4) Quality Gates (Definition of "Done")

- **Build hygiene:**
  - Clean build on both Dev and Release schemes with zero warnings (current warning-as-error policy maintained).
  - Reproducible builds: all dependencies pinned to exact versions or commit hashes (no branch references).
  - CI workflow passes on every push and PR to default branch.

- **Tests:**
  - Package-level unit tests run and pass (`xcodebuild -scheme SSHCore test` at minimum).
  - Critical path coverage: auth resolution, host-key validation, connection lifecycle, secure storage read/write.
  - No empty `<Testables>` in scheme files.

- **Lint / static analysis:**
  - Formatting tool configured and passing (`.swiftformat` or `.swiftlint.yml` at repo root).
  - Zero force unwraps in main app code (`Termex/` directory).
  - Concurrency sanitiser enabled in debug scheme — zero data race warnings on core flows.

- **Runtime health:**
  - No leaked SSH connections after session teardown (verifiable via Instruments Allocations).
  - No retained sensitive material after disconnect (passphrases, keys cleared from heap).
  - No critical-level log messages during normal operation.

- **UX baseline:**
  - All interactive controls have accessibility labels.
  - UI renders correctly at all Dynamic Type sizes (standard through accessibility XXL).
  - Error states show user-actionable messages (not raw error descriptions).
  - Onboarding, terminal, and paywall flows complete without UI glitches on current devices.

- **Security baseline:**
  - All secrets in Keychain (already enforced via `LocalSecureStore`).
  - No sensitive data in logs (`privacy: .private` maintained).
  - No HTTP endpoints (already clean).
  - App Transport Security: no exceptions configured (already clean).
  - `DEV_UNLOCK` flag only active in Debug build configuration (already enforced).

---

## 5) Design/UX Alignment Notes

- **Current UI patterns:**
  - Standard platform navigation (lists, forms, sheets, alerts, confirmation dialogs).
  - Tab-based root navigation (servers, workspaces, tools, settings).
  - Multi-step onboarding wizard with inline validation.
  - Terminal emulation via UIKit bridge (`UIViewRepresentable`).
  - Extra-keys toolbar for terminal input (Esc, Tab, Ctrl, arrows, pipe).

- **Inconsistencies / UX debt:**
  - Onboarding uses hardcoded icon/frame sizes (`88×88`, `32×32` in `OnboardingView.swift`) that don't adapt to device class or accessibility size.
  - Extra keys bar uses fixed `.system(size: 14)` font (`ExtraKeysView.swift`) — may be too small on larger devices or for users with accessibility needs.
  - Workspace empty-state uses `.system(size: 32)` and `.system(size: 28)` (`TerminalWorkspaceView.swift`) — should use semantic fonts.
  - `DocumentPicker.swift` uses `DispatchQueue.main.async` for UI callbacks; could use `@MainActor` for consistency with rest of codebase.
  - No visual distinction between demo-mode and live-mode in server list (only terminal overlay shows demo state).

- **Proposed design corrections:**
  - Replace all hardcoded dimensions with `@ScaledMetric` or relative layout.
  - Use semantic font styles (`.title`, `.headline`, `.body`, `.caption`) throughout.
  - Add persistent demo-mode indicator (e.g., badge on navigation bar) so users always know they're in demo mode.
  - Standardise error presentation: use `.alert` for blocking errors, inline banners for recoverable warnings.

- **Accessibility checklist:**
  - [ ] Add `.accessibilityLabel` to all buttons, icons, and interactive controls.
  - [ ] Add `.accessibilityHint` to non-obvious actions (e.g., swipe-to-delete, long-press).
  - [ ] Ensure focus order is logical on all screens (test with VoiceOver).
  - [ ] Verify contrast ratios meet WCAG AA for all text/background combinations.
  - [ ] Support Dynamic Type across all UI (no fixed font sizes for non-terminal UI).
  - [ ] Ensure terminal extra-keys bar is navigable via VoiceOver.
  - [ ] Test full keyboard navigation on external keyboard (iPad).

---

## 6) Performance and Resource Plan

- **Identified hotspots:**
  - **Terminal output streaming:** `Task.detached` loop reading SSH shell output (`TerminalScreen.swift` lines ~123–226). High-frequency data path — any allocation in the hot loop impacts scroll performance.
  - **Connection cache unbounded growth:** `SSHClient.activeConnections` dictionary grows without eviction (`SSHClient.swift`). Long-running sessions with many servers could accumulate idle connections.
  - **SwiftData queries on main actor:** `@Query` properties in list views (`KeysView.swift`, `SnippetsView.swift`, `KnownHostsView.swift`) fetch on every view update. Large datasets could stall UI.
  - **Startup cost:** `TermexApp.init()` synchronously creates `ModelContainer` and registers crypto algorithms. If the database is large (many servers/keys), this blocks app launch.
  - **Onboarding SSH verification:** Live connection test during onboarding runs inline — slow/unreachable hosts block the onboarding flow.

- **Proposed measurements:**
  - Instrument terminal output loop with `os_signpost` to measure per-frame processing time.
  - Track `activeConnections.count` over session lifetime via structured logging.
  - Profile app launch time with Instruments Time Profiler (target: <1s to first frame).
  - Measure SwiftData query duration on lists with 50+ items.

- **Optimisation backlog:**
  - Add connection eviction (TTL or max-idle) to `SSHClient` cache.
  - Move `ModelContainer` initialisation off the main thread (use async init with loading state).
  - Consider `@Query` with fetch limits / pagination for key and snippet lists.
  - Add timeout with user-visible progress for onboarding connection verification.

---

## 7) Security & Privacy Review

- **Secrets management:**
  - ✅ Passwords, private keys, passphrases stored in Keychain via `LocalSecureStore` with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
  - ⚠️ `passphraseCache` (in-memory `[String: String]`) in `TerminalScreen.swift` retains passphrases after disconnect — must be zeroed.
  - ⚠️ Legacy file-store migration (`LocalSecureStore.swift` lines ~57–67) reads unencrypted files briefly during migration — acceptable for one-time upgrade but should log completion and verify cleanup.
  - ✅ `DEV_UNLOCK` compile flag only in Debug configuration — not present in Release builds.

- **Data handling:**
  - ✅ SwiftData with CloudKit sync uses platform encryption at rest.
  - ✅ Logging uses `privacy: .private` for sensitive values.
  - ⚠️ Demo mode flag stored in `UserDefaults` (unencrypted) — low risk but could allow trivial bypass of demo gating. Consider moving to Keychain or validating server-side.
  - ⚠️ `@AppStorage("hasCompletedOnboarding")` in `ContentGate.swift` — manipulable via defaults; low impact.

- **Network hardening:**
  - ✅ No HTTP endpoints; all URLs are HTTPS or SSH protocol.
  - ✅ No ATS exceptions configured.
  - ✅ Host-key validation enforced with user-consent flow and mismatch detection.
  - ✅ SSH connections via NIO with proper TLS/SSH handshake.
  - ⚠️ Default connection timeout hardcoded at 12 seconds (`SSHClient.swift`) — should be configurable and documented.

- **Supply-chain hygiene:**
  - ⚠️ `swift-subprocess` dependency pinned to `main` branch (`Packages/TerminalKit/Package.swift`) — must pin to release tag or commit.
  - ⚠️ `SwiftTerm` pinned to commit hash only — no version tag makes update tracking harder.
  - ✅ All Apple dependencies (`swift-nio`, `swift-crypto`, `swift-asn1`, etc.) pinned to exact versions.
  - ⚠️ `SshConfig` (third-party, `xxlabaza/SshConfig`) at v1.0.1 — verify maintenance status and consider alternatives if abandoned.
  - Recommendation: add a dependency update review cadence; pin all dependencies to exact versions or commit hashes.

---

## 8) Technical Debt Register

| Debt Item | Why It Hurts | Minimal Remediation | Guardrail |
|-----------|-------------|---------------------|-----------|
| `TerminalScreen.swift` is a monolith (~900+ lines mixing view model, connection logic, forward management, passphrase handling) | Untestable, hard to reason about lifecycle, high merge-conflict risk | Extract `ConnectionManager`, `ForwardManager`, `PassphraseResolver` as separate types composed by the view model | Lint rule or CI check for max file length (e.g., 500 lines) |
| `UserDefaults` keys are scattered string literals | Typo risk, no discoverability, no refactoring safety | Create `AppStorageKeys` enum/struct with static constants | Grep-based CI check: no raw string `forKey:` outside constants file |
| No test infrastructure for main app | Core flows (auth, connection, onboarding) have zero automated coverage | Add test target to Xcode project; write tests for `LocalSecureStore`, `KnownHostsStore`, `ContentGate` state transitions | CI gate: tests must pass before merge |
| Vendored `swift-nio-ssh` with 52+ force unwraps and 16 TODOs | Crashes in edge cases (malformed packets, unexpected state transitions); RFC compliance gaps | Prioritise fixes in state machine and parser force unwraps; add fuzz testing for packet parsing | Track force-unwrap count in CI; fail on increase |
| No linting/formatting standard for main app | Inconsistent style across contributors; no automated enforcement | Add `.swiftformat` at repo root with project conventions | CI step: format check (fail on diff) |
| Mixed concurrency patterns (`DispatchQueue.main.async` vs `@MainActor`) | Potential data races; harder to audit thread safety | Migrate remaining `DispatchQueue.main` calls to `@MainActor` | Enable strict concurrency checking (`-strict-concurrency=complete`) |
