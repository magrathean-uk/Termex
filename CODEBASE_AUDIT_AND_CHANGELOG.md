# Nodex Codebase Audit and Change Log

Date: 2026-04-03

This document records the full review and improvement pass performed on the delivered source tree for the Nodex iOS Linux monitoring app.

Important repo-state note:
- The delivered archive arrived with a dirty Git working tree relative to checked-in history.
- This audit treats the delivered tree as the source of truth.
- The "changed in this pass" sections below list intentional modifications made during this intervention rather than pretending the Git index represented a clean baseline.

## A. Repository map

### Targets
- `Nodex` — main iOS app target in `Nodex.xcodeproj`
- No native unit-test target
- No native UI-test target

### Schemes
- `Nodex`
- `Nodex Dev`

### Packages
- Vendored local package: `Packages/swift-nio-ssh`
- `Package.resolved` pins SwiftNIO-family dependencies plus `swift-crypto`, `swift-atomics`, `swift-collections`, `swift-asn1`, `swift-system`

### Major folders
- `Nodex/App` — app entry, app lifecycle, background/session handling, orchestration
- `Nodex/Core` — design system, logging, utilities
- `Nodex/Models` — domain models, SwiftData records, stores, settings
- `Nodex/Services/SSH` — SSH transport, auth, parsing, PTY, crypto helpers
- `Nodex/Services/Subscription` — StoreKit entitlement and purchase handling
- `Nodex/UI` — onboarding, overview/dashboard, network, services, docker, history, settings, paywall
- `.github` — repo meta and CI workflow
- top-level docs — README, feature docs, SSH/auth/encryption docs, repo improvement plan

### Major feature areas
- onboarding / first run
- saved hosts and switching
- password and SSH private-key authentication
- host-key trust / mismatch handling
- overview dashboard
- network metrics and live streaming
- services monitoring and actions
- alerts / journal aggregation
- docker / podman monitoring and actions
- historical metrics and CSV export
- settings / security / subscription / demo mode

### Inferred architecture summary
- **Fact:** `NodexApp` builds `DataContainer`, runs `DataMigration.migrateIfNeeded`, configures `MetricsStore`, `KnownHostsStore`, `SSHKeyStore`, then renders `ContentGate`.
- **Fact:** `ContentGate` gates onboarding and paywall flow.
- **Fact:** `RootTabView` hosts Overview, Network, Services, Docker, and Settings.
- **Fact:** `AppViewModel` remains the primary coordinator across selected host state, connection lifecycle, polling, metrics, services, docker, alerts, and some navigation.
- **Fact:** SSH execution flows through `MonitoringService` / `NetworkMonitorService` into `SSHClient`, `RealSSHExecutor`, PTY runners, and `swift-nio-ssh`.
- **Inference:** The intended product is an agentless iOS monitoring and lightweight management client for Linux systems, optimized for overview-first operations rather than terminal workflows.

### Connection / session / data-flow map
1. `NodexApp`
   - configures persistence and shared stores
   - injects `AppViewModel`
2. `ContentGate`
   - routes to onboarding, paywall, or main shell
3. `RootTabView`
   - handles tabs, server switching, host-key trust sheets, lifecycle hooks
4. `AppViewModel`
   - owns current `HostConfig`
   - connects / disconnects / retries
   - primes snapshot / services / public IP
   - starts polling and feature-specific refresh loops
5. `MonitoringService`
   - issues monitoring commands over SSH
   - parses raw output into domain models
6. `SSHClient`
   - manages live connections/channels per host
   - multiplexes fast / ops / logs work
7. Persistence / trust
   - `MetricsStore` for history
   - `KnownHostsStore` for trusted host keys
   - `SSHKeyStore` for imported key metadata
   - `KeychainHelper` for passwords, private keys, passphrases, and sudo secrets

### Metrics collection and refresh map
- initial connect:
  - `connect()` -> `primeConnection()` -> seed snapshot / services / public IP
- ongoing refresh:
  - `pollLoop()` drives `performPollOnce()`
  - fast poll for core metrics
  - slower static enrichment for mounts/interfaces/throughput inputs
  - separate slower public-IP work
- side pollers:
  - services polling
  - alerts polling
  - docker polling
  - manual live network stream
- resilience:
  - heartbeat
  - reconnect with exponential backoff + jitter
  - background grace via `BackgroundSessionKeeper`

### Screen / navigation map
- `ContentGate`
  - onboarding flow
  - paywall
  - main tab shell
- `RootTabView`
  - Overview
  - Network
  - Services
  - Docker
  - Settings
- secondary surfaces
  - host-key trust prompt
  - host-key mismatch alert
  - onboarding-from-settings flow
  - SSH key library
  - history
  - alert detail

## B. Coverage report

### What was reviewed
- app code under:
  - `Nodex/App`
  - `Nodex/Core`
  - `Nodex/Models`
  - `Nodex/Services/SSH`
  - `Nodex/Services/Subscription`
  - `Nodex/UI`
- project/config:
  - `Nodex.xcodeproj/project.pbxproj`
  - shared schemes
  - `Package.resolved`
  - `.gitignore`
- docs:
  - `README.md`
  - `FEATURES.md`
  - `HOW_IT_WORKS.md`
  - `SSH_AUTH_IMPLEMENTATION.md`
  - `SSH_AUTH_DIAGNOSTIC_GUIDE.md`
  - `APP_ENCRYPTION_DOCUMENTATION.md`
  - `REPO_IMPROVEMENT_PLAN.md`
- resource/config surfaces:
  - `PrivacyInfo.xcprivacy`
  - `Products.storekit`
  - asset catalog structure
- vendored package boundary:
  - `Packages/swift-nio-ssh/Package.swift`
  - package layout and integration points

### What was partially reviewed
- vendored `swift-nio-ssh` internals:
  - package structure and integration points were reviewed
  - not every source file was audited line-by-line
- asset catalogs/icons:
  - structure reviewed
  - no visual pixel audit of every asset
- StoreKit metadata:
  - structure reviewed
  - not runtime-tested here

### What was changed in this pass
- `Nodex/Models/Models.swift`
- `Nodex/Models/Data/DataContainer.swift`
- `Nodex/Models/Data/PersistentModels.swift`
- `Nodex/Models/Stores/MetricsStore.swift`
- `Nodex/Models/Stores/HostKeyTrustStore.swift`
- `Nodex/Models/Stores/SSHKeyStore.swift`
- `Nodex/Services/SSH/Client/RealSSHExecutor.swift`
- `Nodex/Services/Subscription/SubscriptionManager.swift`
- `Nodex/App/AppViewModel.swift`
- `Nodex/App/AppViewModel+Connection.swift`
- `Nodex/App/AppViewModel+Polling.swift`
- `Nodex/App/AppViewModel+Helpers.swift`
- `Nodex/App/AppViewModel+Services.swift`
- `Nodex/App/AppViewModel+Demo.swift`
- `Nodex/UI/Navigation/RootTabView.swift`
- `Nodex/UI/Screens/Onboarding/ServerDraft.swift`
- `Nodex/UI/Screens/Onboarding/OnboardingConnectionAuthStep.swift`
- `Nodex/UI/Screens/Onboarding/OnboardingView.swift`
- `Nodex/UI/Screens/Settings/SSHKeyLibraryView.swift`
- `Nodex/UI/Screens/Settings/ServerDetailView.swift`
- `Nodex/UI/Screens/History/HistoryView.swift`
- `Nodex/UI/Screens/Paywall/PaywallView.swift`
- `Nodex.xcodeproj/project.pbxproj`
- `.github/workflows/ios-build.yml`
- `CODEBASE_AUDIT_AND_CHANGELOG.md`

### What could not be verified here
- native Xcode build on macOS
- simulator launch
- device runtime
- `xcodebuild test`
- App Store archive/signing validation
- real SSH sessions against Linux hosts
- on-device StoreKit purchase flow

### Verification performed here
- **Fact:** every Swift file under `Nodex/` was syntax-checked with `swiftc -frontend -parse` on Linux.
- **Fact:** the full parse pass completed successfully across 76 Swift files.
- **Unknown:** native iOS type-check/build warnings and runtime behavior still require Xcode/macOS validation.

### Checklist status
- **Reviewed:** app structure, domain modeling, SSH/session layer, host/auth/key flows, trust model, metrics pipeline, dashboard/navigation, background hooks, errors/diagnostics, project config, docs, CI setup
- **Changed:** auth/key flow, persistence, task ownership, fingerprint normalization, background disconnect behavior, network streaming behavior, release config, CI
- **Needs runtime verification:** onboarding, encrypted-key auth, reconnect/background transitions, paywall flow, Release archive
- **Blocked by environment:** native iOS build/test on macOS

## C. Executive summary

### Top issues found
- Encrypted OpenSSH keys were supported at parser/crypto level but not in actual onboarding/import/auth flows.
- Metrics/history deletion was not reliably deleting persisted records.
- Docker capability persistence dropped important flags after relaunch.
- Host-key fingerprint representation was inconsistent across trust and executor paths.
- Seed/public-IP tasks had stale-write risk across reconnects, host switches, and background transitions.
- Background grace expiry disconnected the app as if the user had manually disabled it, suppressing automatic reconnect and wiping prefetch state.
- Resetting app data left SSH key-library metadata behind.
- The Network tab silently started live SSH streaming despite presenting it as a manual Start/Stop action.
- Project configuration had release blockers: impossible deployment target and missing Release header search paths.
- The repo had no app tests, no UI tests, and no CI workflow.

### Top improvements made
- Added end-to-end encrypted private-key support with passphrase handling and Keychain-backed companion passphrase storage.
- Fixed persisted metrics deletion and host-delete cleanup.
- Fixed capability persistence for Docker/Podman behavior.
- Normalized host-key fingerprints across trust and executor paths.
- Hardened task ownership for seed/public-IP work and background transitions.
- Fixed background expiry to preserve reconnect eligibility and cached UI state instead of acting like a manual disconnect.
- Cleared SSH key-library metadata during full app reset.
- Stopped implicit network-stream auto-start on tab entry.
- Redacted and structured SSH diagnostics.
- Fixed release/config blockers and added a GitHub Actions build workflow.
- Hardened CSV export filenames and removed unsafe paywall URL force unwraps.

### Release blockers remaining
- no native app test target
- no native macOS/Xcode verification from this environment
- no versioned SwiftData schema/migration plan
- simulator secret fallback still uses `UserDefaults`
- `AppViewModel` is still too central for long-term growth

### Strongest parts of the codebase
- solid SSH/PTY foundation
- practical monitoring-oriented command selection
- broad parser coverage across system metrics, services, journal, and docker
- coherent product direction and good dashboard density
- good baseline host-key trust UX

### Weakest parts of the codebase
- oversized central orchestration in `AppViewModel`
- absence of automated guardrails
- weak data/schema evolution story
- secret handling policy not yet mature
- multi-host management is functional but still thin

### What breaks first if left unchanged
1. future schema/model upgrades
2. parser or SSH regressions shipping unnoticed
3. stale-state races in multi-host/reconnect flows
4. Release-only build/config issues
5. user trust in deleted/reset historical data

## D. Detailed findings

### NDX-01 — Encrypted private keys existed in the crypto layer but not in product flows
- **Severity:** High
- **Confidence:** High
- **Category:** Authentication / Security / UX
- **Files / symbols / screens affected:** `SSH_AUTH_DIAGNOSTIC_GUIDE.md`, `SSH_AUTH_IMPLEMENTATION.md`, `SSHKeyStore.importKey`, `RealSSHExecutor.createAuthDelegate`, `OnboardingView`, `OnboardingConnectionAuthStep`, `SSHKeyLibraryView`, `ServerDetailView`
- **Evidence:**
  - **Fact:** repo docs explicitly described an encrypted-key support gap.
  - **Fact:** app flows passed `passphrase: nil` through key-parse/import/auth paths.
  - **Fact:** onboarding and edit flows did not carry a complete passphrase lifecycle.
- **Why it matters:** This is a primary SSH product path.
- **User impact:** valid encrypted keys appeared broken.
- **Engineering impact:** parser-layer capability diverged from product behavior.
- **Fixed now:** Yes
- **What changed:** added passphrase-aware key import, validation, Keychain storage, onboarding/edit passphrase UI, and runtime auth parsing with passphrase injection.
- **Verification needed after fix:** encrypted RSA + Ed25519 success path, wrong-passphrase path, library import path, edit-existing-host path.

### NDX-02 — Metrics/history deletion was not reliably deleting persisted records
- **Severity:** High
- **Confidence:** High
- **Category:** Data integrity
- **Files / symbols / screens affected:** `MetricsStore.clearRecords`, `MetricsStore.clearAllRecords`, `MetricsStore.resetAll`, `AppViewModel.deleteServer`, `HistoryView`
- **Evidence:**
  - **Fact:** clear/reset flows did not comprehensively delete persisted `MetricRecordData` rows.
  - **Fact:** server deletion did not clear that server’s history.
- **Why it matters:** monitoring history is part of the product trust boundary.
- **User impact:** cleared history could return after relaunch.
- **Engineering impact:** in-memory and persisted state diverged.
- **Fixed now:** Yes
- **What changed:** store-level deletion/reset paths now remove persisted rows and server deletion clears host history.
- **Verification needed after fix:** clear history, relaunch, confirm history remains empty.

### NDX-03 — Docker capability persistence lost important flags
- **Severity:** High
- **Confidence:** High
- **Category:** Persistence / Feature correctness
- **Files / symbols / screens affected:** `ServerConfigRecord`, `toHostConfig()`, docker behavior paths
- **Evidence:**
  - **Fact:** persisted server config did not store `dockerNeedsSudo` and `isPodman`.
  - **Fact:** capability reconstruction only used a subset of flags.
- **Why it matters:** these flags affect whether docker commands work and how they are invoked.
- **User impact:** Docker behavior could fail or drift after relaunch.
- **Engineering impact:** capability detection was not deterministic across sessions.
- **Fixed now:** Yes
- **What changed:** persistence now stores and rehydrates the missing capability flags.
- **Verification needed after fix:** relaunch on docker-with-sudo and podman hosts.

### NDX-04 — Host-key fingerprint representation was inconsistent
- **Severity:** High
- **Confidence:** High
- **Category:** Trust / Security / UX
- **Files / symbols / screens affected:** `HostKeyTrustStore`, `KnownHostsStore`, `HostKeyInfo`, `RealSSHExecutor`
- **Evidence:**
  - **Fact:** fingerprint formatting differed across trust/executor/key-management paths, especially around SHA256/base64 normalization.
- **Why it matters:** host-key verification is the security boundary for the SSH-backed product.
- **User impact:** confusing trust prompts and mismatch handling.
- **Engineering impact:** subtle trust bugs and harder diagnosis.
- **Fixed now:** Yes
- **What changed:** introduced centralized fingerprint normalization and applied it consistently.
- **Verification needed after fix:** reconnect to already-trusted hosts and confirm no duplicate/mismatch churn.

### NDX-05 — Seed/public-IP tasks could outlive host switches and background transitions
- **Severity:** High
- **Confidence:** High
- **Category:** Lifecycle / Concurrency / Correctness
- **Files / symbols / screens affected:** `AppViewModel+Connection`, `AppViewModel+Polling`, `AppViewModel+Helpers`
- **Evidence:**
  - **Fact:** seed/public-IP work was not consistently tracked or cancelled.
  - **Fact:** selected-host guards before applying async results were incomplete.
  - **Fact:** `resetConnectionState(preservingPrefetch:)` still reset `hasConnectedOnce` even when asked to preserve state.
- **Why it matters:** stale data in a monitoring app is worse than no data.
- **User impact:** wrong public IP, stale cards, confusing reconnect state.
- **Engineering impact:** ghost concurrency bugs.
- **Fixed now:** Yes
- **What changed:** added tracked `servicesSeedTask` / `publicIPTask`, stronger cancellation, selected-host guards, and correct prefetch preservation.
- **Verification needed after fix:** rapid host switching, connect/disconnect churn, background/foreground transitions.

### NDX-06 — Background expiry acted like a manual disconnect
- **Severity:** High
- **Confidence:** High
- **Category:** Lifecycle / UX / Correctness
- **Files / symbols / screens affected:** `AppViewModel+Helpers`, `AppViewModel+Connection`, `BackgroundSessionKeeper`
- **Evidence:**
  - **Fact:** background grace expiry flowed through disconnect logic that marked the session as manually disconnected.
  - **Fact:** that same path reset live data instead of preserving prefetch state.
- **Why it matters:** this blocks automatic recovery and makes the app feel unreliable after backgrounding.
- **User impact:** returning to the app could show a cold disconnected state even when the user never chose to disconnect.
- **Engineering impact:** reconnect behavior becomes stateful and hard to reason about.
- **Fixed now:** Yes
- **What changed:** disconnect now distinguishes manual vs system-driven teardown, and background expiry preserves reconnect eligibility and cached UI data.
- **Verification needed after fix:** background the app past grace expiry, then foreground and confirm reconnect behavior.

### NDX-07 — The Network tab auto-started live streaming despite a manual Start/Stop UI
- **Severity:** Medium
- **Confidence:** High
- **Category:** UX / Performance / Battery
- **Files / symbols / screens affected:** `RootTabView.updateNetworkStreaming`, `NetworkView`, `AppViewModel.startNetworkStreaming`
- **Evidence:**
  - **Fact:** `RootTabView` auto-started network streaming on tab selection when connected.
  - **Fact:** `NetworkView` separately presented streaming as an explicit user control.
- **Why it matters:** this affects battery, server load, and user trust.
- **User impact:** entering the tab started remote streaming without an explicit user action.
- **Engineering impact:** hidden side effects made performance issues harder to reason about.
- **Fixed now:** Yes
- **What changed:** entering the Network tab no longer auto-starts streaming; leaving the tab or losing connection still stops it.
- **Verification needed after fix:** confirm streaming only starts from the explicit Start control.

### NDX-08 — SSH diagnostics were noisy and too close to sensitive internals
- **Severity:** Medium
- **Confidence:** High
- **Category:** Logging / Security / Supportability
- **Files / symbols / screens affected:** `RealSSHExecutor.swift`
- **Evidence:**
  - **Fact:** diagnostics used raw `NSLog`.
  - **Fact:** auth-path logging included overly raw details, including full public-key text.
- **Why it matters:** SSH diagnostics should be actionable and redactable.
- **User impact:** poor support signals and overly noisy logs.
- **Engineering impact:** weaker diagnostic discipline.
- **Fixed now:** Yes
- **What changed:** switched to structured logging, redacted auth-method descriptions, removed raw public-key logging, kept fingerprint-level detail.
- **Verification needed after fix:** inspect auth/host-key failure logs.

### NDX-09 — Build/release configuration had concrete blockers
- **Severity:** Critical
- **Confidence:** High
- **Category:** Build / Release
- **Files / symbols / screens affected:** `Nodex.xcodeproj/project.pbxproj`, `PaywallView`
- **Evidence:**
  - **Fact:** project settings contained `IPHONEOS_DEPLOYMENT_TARGET = 26.0`.
  - **Fact:** Release config lacked the CBcrypt header search paths present in Debug/Dev.
  - **Fact:** `PaywallView` force-unwrapped legal URLs.
- **Why it matters:** these are direct build/archive or crash risks.
- **User impact:** build failure or avoidable runtime crash.
- **Engineering impact:** Debug/Release drift hides real release problems.
- **Fixed now:** Yes
- **What changed:** deployment target reset to `17.0`, Release header search paths aligned with Debug/Dev, paywall URL unwraps removed.
- **Verification needed after fix:** Debug/Release build and archive on macOS.

### NDX-10 — CSV export used unsanitized server names as filenames
- **Severity:** Medium
- **Confidence:** High
- **Category:** UX / File handling
- **Files / symbols / screens affected:** `HistoryView.exportData()`
- **Evidence:**
  - **Fact:** export filename was derived directly from `hostConfig.displayName`.
- **Why it matters:** export is a user-facing interoperability surface.
- **User impact:** export could fail for valid custom host names.
- **Engineering impact:** bug appears intermittent because it depends on naming.
- **Fixed now:** Yes
- **What changed:** sanitized filename components before writing the CSV.
- **Verification needed after fix:** export with slashes, colons, emoji, and long names.

### NDX-11 — Resetting app data left SSH key-library metadata behind
- **Severity:** Medium
- **Confidence:** High
- **Category:** Data hygiene / Security / UX
- **Files / symbols / screens affected:** `AppViewModel+Demo.resetAppData`, `SSHKeyStore`
- **Evidence:**
  - **Fact:** full app reset removed servers and known hosts but did not delete `SSHKeyRecord` metadata.
- **Why it matters:** reset flows should not leave behind partial credential artifacts.
- **User impact:** "reset app" could still leave old imported key entries visible after relaunch.
- **Engineering impact:** reset semantics were inconsistent across persistence layers.
- **Fixed now:** Yes
- **What changed:** full app reset now deletes SSH key-library records too.
- **Verification needed after fix:** run reset, relaunch, confirm no SSH key records remain.

### NDX-12 — Host deletion did not fully clean up security/persistence side effects
- **Severity:** Medium
- **Confidence:** High
- **Category:** Cleanup / Security / Data integrity
- **Files / symbols / screens affected:** `AppViewModel+Helpers.deleteServer`
- **Evidence:**
  - **Fact:** deleting a host did not clear that host’s history.
  - **Fact:** auth companion passphrases and known-host trust entries were not fully cleaned up.
- **Why it matters:** deleting a host should remove its related secrets and trust state.
- **User impact:** old history/trust data could linger for deleted hosts.
- **Engineering impact:** cleanup paths become harder to reason about over time.
- **Fixed now:** Yes
- **What changed:** host deletion now clears history, auth secrets, companion passphrases, sudo secrets, and known-host entries.
- **Verification needed after fix:** delete a configured host and confirm all related artifacts are gone.

### NDX-13 — Trusted-host migration harness had a debug compile hazard
- **Severity:** Low
- **Confidence:** High
- **Category:** Build hygiene
- **Files / symbols / screens affected:** `HostKeyTrustStore.swift`
- **Evidence:**
  - **Fact:** the debug-only migration harness contained a stray extra `)` in the fallback error message path.
- **Why it matters:** dead or broken debug harnesses erode confidence in maintenance code.
- **User impact:** none in production, but it weakens developer verification paths.
- **Engineering impact:** unnecessary debug-build risk.
- **Fixed now:** Yes
- **What changed:** corrected the syntax hazard.
- **Verification needed after fix:** compile debug builds on macOS.

### NDX-14 — Quality guardrails were largely absent
- **Severity:** High
- **Confidence:** High
- **Category:** Testing / Release engineering / DX
- **Files / symbols / screens affected:** project structure, `.github`, whole app
- **Evidence:**
  - **Fact:** no app test target exists.
  - **Fact:** no UI test target exists.
  - **Fact:** no CI workflow existed in the delivered source tree.
- **Why it matters:** the repo effectively had no automated brake system.
- **User impact:** regressions can ship silently.
- **Engineering impact:** every refactor is riskier and slower.
- **Fixed now:** Partially
- **What changed:** added a GitHub Actions workflow that resolves packages and builds both schemes.
- **Better long-term fix:** add app unit tests, UI smoke tests, and parser/auth/store regression coverage.
- **Verification needed after fix:** run CI on macOS and add `xcodebuild test` once test targets exist.

### NDX-15 — Data evolution is not production-hardened yet
- **Severity:** High
- **Confidence:** High
- **Category:** Data / Migration / Reliability
- **Files / symbols / screens affected:** `DataContainer`, `DataMigration`, SwiftData-backed stores
- **Evidence:**
  - **Fact:** the app uses raw `Schema(...)` without `VersionedSchema` / `SchemaMigrationPlan`.
  - **Fact:** if persistent store init fails, `DataContainer` falls back to an in-memory store.
  - **Fact:** migration is a one-time `UserDefaults` flag, not a durable schema-evolution strategy.
- **Why it matters:** future model changes or store failures can create upgrade pain or silent data-loss behavior.
- **User impact:** upgrade risk and possible disappearing data.
- **Engineering impact:** every model change becomes riskier than it should be.
- **Fixed now:** Partially
- **What changed:** persistent-store fallback now logs as a fault instead of being effectively debug-only.
- **Better long-term fix:** adopt `VersionedSchema` + `SchemaMigrationPlan` and remove silent in-memory fallback in release builds.
- **Verification needed after fix:** simulate upgrade from older stores and failure scenarios.

### NDX-16 — Secret handling still has a simulator-only weakness
- **Severity:** Medium
- **Confidence:** High
- **Category:** Security
- **Files / symbols / screens affected:** `KeychainHelper` in `Models.swift`
- **Evidence:**
  - **Fact:** simulator fallback stores secret material in `UserDefaults`.
- **Why it matters:** the app handles passwords, private keys, passphrases, and sudo secrets.
- **User impact:** mainly dev/test risk, but still worth hardening.
- **Engineering impact:** simulator and device secret behavior differ materially.
- **Fixed now:** No
- **Minimal fix:** loud debug assertions/warnings and explicit release guarantees.
- **Better long-term fix:** replace simulator fallback with safer local encryption or eliminate it.
- **Verification needed after fix:** confirm no release artifact can depend on the simulator fallback path.

### NDX-17 — Architecture still has unnecessary coupling and dead edges
- **Severity:** Medium
- **Confidence:** High
- **Category:** Architecture / Maintainability
- **Files / symbols / screens affected:** `AppViewModel` family, onboarding, polling, stores, root flow
- **Evidence:**
  - **Fact:** `AppViewModel` still acts as the central hub for connection, polling, metrics, navigation, services, docker, alerts, and preferences.
  - **Fact:** some helper logic remains duplicated across features.
  - **Fact:** a few abstractions and commands still appear unused.
- **Why it matters:** this is the next scaling limit of the codebase.
- **User impact:** slower feature delivery and more regression risk over time.
- **Engineering impact:** harder testing, weaker ownership, more concurrency risk.
- **Fixed now:** No, beyond targeted surgical fixes.
- **Minimal fix:** deduplicate helpers and remove dead SSH abstractions.
- **Better long-term fix:** extract repositories/controllers for hosts, credentials, connection state, and polling.
- **Verification needed after fix:** rebuild and re-run multi-host/manual smoke once those boundaries exist.

## E. Implemented changes

### IMP-01
- **Type:** feature / security
- **Files changed:** `Nodex/Models/Models.swift`
- **What changed:** added Keychain helpers for string values and companion passphrase IDs; added normalized SSH fingerprint helper; added safer auth-method diagnostics.
- **Why this approach was chosen:** it extends existing secret-storage patterns instead of inventing a second secret system.
- **Risk of change:** Low
- **Follow-up needed:** biometric policy for passphrase retrieval.

### IMP-02
- **Type:** feature / security
- **Files changed:** `Nodex/Models/Stores/SSHKeyStore.swift`
- **What changed:** key import now supports encrypted keys, computes fingerprint/type with the supplied passphrase, and stores a companion passphrase in Keychain.
- **Why this approach was chosen:** it aligns the product layer with parser capabilities already present in the repo.
- **Risk of change:** Medium
- **Follow-up needed:** regression tests across encrypted key variants.

### IMP-03
- **Type:** feature / UX / security
- **Files changed:** `Nodex/UI/Screens/Onboarding/ServerDraft.swift`, `Nodex/UI/Screens/Onboarding/OnboardingConnectionAuthStep.swift`, `Nodex/UI/Screens/Onboarding/OnboardingView.swift`
- **What changed:** added passphrase-aware onboarding for private keys, including temp validation and cleanup for auth testing.
- **Why this approach was chosen:** onboarding is a primary auth path and could not remain second-class.
- **Risk of change:** Medium
- **Follow-up needed:** simulator/device validation with document picker and wrong-passphrase retries.

### IMP-04
- **Type:** feature / UX / security
- **Files changed:** `Nodex/UI/Screens/Settings/SSHKeyLibraryView.swift`, `Nodex/UI/Screens/Settings/ServerDetailView.swift`
- **What changed:** added encrypted-key import, passphrase prompt/storage, library selection with passphrase retrieval, and edit-time passphrase preservation/clearing logic.
- **Why this approach was chosen:** key-library and server-edit flows had to match onboarding behavior.
- **Risk of change:** Medium
- **Follow-up needed:** add “used by host(s)” metadata for imported keys.

### IMP-05
- **Type:** fix / security / cleanup
- **Files changed:** `Nodex/Services/SSH/Client/RealSSHExecutor.swift`
- **What changed:** injected stored passphrases into runtime key auth, redacted auth logging, removed raw public-key logging, improved key-validation diagnostics.
- **Why this approach was chosen:** the executor is the main choke point for SSH auth behavior.
- **Risk of change:** Medium
- **Follow-up needed:** real-host auth regression matrix.

### IMP-06
- **Type:** fix / security
- **Files changed:** `Nodex/Models/Stores/HostKeyTrustStore.swift`, `Nodex/Models/Data/PersistentModels.swift`, `Nodex/Services/SSH/Client/RealSSHExecutor.swift`
- **What changed:** normalized host-key fingerprints and applied normalization at fetch/upsert/use sites.
- **Why this approach was chosen:** a single normalization boundary is safer than scattered string handling.
- **Risk of change:** Low
- **Follow-up needed:** trust-store unit tests.

### IMP-07
- **Type:** fix / persistence
- **Files changed:** `Nodex/Models/Data/PersistentModels.swift`
- **What changed:** added missing Docker capability persistence fields and centralized config reapplication.
- **Why this approach was chosen:** the persistence model itself was incomplete.
- **Risk of change:** Medium
- **Follow-up needed:** version the schema before more record changes accumulate.

### IMP-08
- **Type:** fix / data integrity
- **Files changed:** `Nodex/Models/Stores/MetricsStore.swift`, `Nodex/App/AppViewModel+Helpers.swift`
- **What changed:** metrics clear/reset paths now delete persisted records, and deleting a server also deletes its history.
- **Why this approach was chosen:** history correctness had to be fixed at store level and destructive-flow level.
- **Risk of change:** Medium
- **Follow-up needed:** deletion/reset/relaunch regression tests.

### IMP-09
- **Type:** fix / concurrency / lifecycle
- **Files changed:** `Nodex/App/AppViewModel.swift`, `Nodex/App/AppViewModel+Connection.swift`, `Nodex/App/AppViewModel+Polling.swift`, `Nodex/App/AppViewModel+Helpers.swift`
- **What changed:** added tracked seed/public-IP task ownership, stronger cancellation, selected-host guards before applying async results, and preserved prefetch state correctly.
- **Why this approach was chosen:** the issue was task ownership, not parser quality.
- **Risk of change:** Medium
- **Follow-up needed:** device testing around backgrounding and rapid host switching.

### IMP-10
- **Type:** fix / lifecycle / UX
- **Files changed:** `Nodex/App/AppViewModel+Connection.swift`, `Nodex/App/AppViewModel+Helpers.swift`
- **What changed:** background expiry and other system-driven disconnect paths no longer mark the session as manually disconnected and no longer wipe cached prefetch data unnecessarily.
- **Why this approach was chosen:** the app should recover from background expiration as a system event, not as a user decision.
- **Risk of change:** Medium
- **Follow-up needed:** background/foreground smoke testing on device.

### IMP-11
- **Type:** fix / UX / performance
- **Files changed:** `Nodex/UI/Navigation/RootTabView.swift`
- **What changed:** network streaming no longer auto-starts just because the Network tab opens.
- **Why this approach was chosen:** it restores alignment between UI wording and runtime side effects.
- **Risk of change:** Low
- **Follow-up needed:** consider exposing stream frequency/cost more clearly.

### IMP-12
- **Type:** fix / UX
- **Files changed:** `Nodex/UI/Screens/History/HistoryView.swift`
- **What changed:** CSV export filenames are now sanitized from host display names.
- **Why this approach was chosen:** simple, high-confidence user-facing hardening.
- **Risk of change:** Low
- **Follow-up needed:** export tests for hostile filenames.

### IMP-13
- **Type:** fix / correctness
- **Files changed:** `Nodex/App/AppViewModel+Services.swift`
- **What changed:** removed a force unwrap in the sudo/process-kill path.
- **Why this approach was chosen:** force unwraps in privileged action paths are unacceptable in a monitoring app.
- **Risk of change:** Low
- **Follow-up needed:** test service actions with and without sudo credentials.

### IMP-14
- **Type:** fix / cleanup
- **Files changed:** `Nodex/Services/Subscription/SubscriptionManager.swift`
- **What changed:** replaced a detached StoreKit transaction observer task with a normal owned `Task`.
- **Why this approach was chosen:** clearer lifecycle ownership and less unnecessary actor-context escape.
- **Risk of change:** Low
- **Follow-up needed:** on-device purchase/restore validation.

### IMP-15
- **Type:** fix / release hardening
- **Files changed:** `Nodex/UI/Screens/Paywall/PaywallView.swift`, `Nodex.xcodeproj/project.pbxproj`
- **What changed:** removed unsafe URL unwraps, fixed deployment target, aligned Release header search paths with Debug/Dev.
- **Why this approach was chosen:** these were direct shipping blockers and crash risks.
- **Risk of change:** Medium
- **Follow-up needed:** Debug/Release build + archive verification.

### IMP-16
- **Type:** config
- **Files changed:** `.github/workflows/ios-build.yml`
- **What changed:** added a macOS CI workflow to resolve packages and build both schemes.
- **Why this approach was chosen:** the repo had no automated build validation at all.
- **Risk of change:** Low
- **Follow-up needed:** add test execution once test targets exist.

### IMP-17
- **Type:** fix / data hygiene
- **Files changed:** `Nodex/App/AppViewModel+Demo.swift`, `Nodex/App/AppViewModel+Helpers.swift`
- **What changed:** full app reset now deletes SSH key metadata, and host deletion now removes related trust/secrets/history artifacts.
- **Why this approach was chosen:** destructive flows must fully clean up persisted state.
- **Risk of change:** Medium
- **Follow-up needed:** destructive-flow regression tests.

### IMP-18
- **Type:** fix / build hygiene
- **Files changed:** `Nodex/Models/Stores/HostKeyTrustStore.swift`, `Nodex/Models/Data/DataContainer.swift`
- **What changed:** fixed the debug migration harness syntax hazard and made persistent-store fallback log as a fault instead of being effectively silent outside debug.
- **Why this approach was chosen:** failure paths should be observable and maintenance code should compile cleanly.
- **Risk of change:** Low
- **Follow-up needed:** native build verification on macOS.

## F. Architecture assessment

### Overall structure
- **Fact:** the repo is sensibly divided into App / Core / Models / Services / UI.
- **Fact:** SSH transport/parsing are not embedded directly in views.
- **Assessment:** broad layering is good; orchestration ownership is still too centralized.

### Cohesion / coupling
- **Fact:** `AppViewModel` still coordinates many unrelated concerns.
- **Fact:** some views still reach into singleton stores directly.
- **Assessment:** cohesion is moderate; coupling remains higher than ideal.

### Feature boundaries
- **Fact:** the repo has screen-level separation and extension splits.
- **Fact:** shared concerns like distro detection and value sanitization still show some duplication.
- **Assessment:** boundaries exist, but they are not yet authoritative enough.

### Dependency direction
- **Fact:** most flows are `UI -> AppViewModel -> Service/Store -> Persistence/SSH`.
- **Assessment:** direction is mostly sane; the main weakness is concentration of responsibility, not inversion itself.

### State ownership
- **Fact:** selected host, connection state, metrics, services, docker, alerts, and several navigation triggers live at app scope.
- **Assessment:** workable now, brittle later.

### Side-effect management
- **Fact:** `SSHClient` and core monitoring services are actor-based, which is a strong foundation.
- **Fact:** detached/background tasks still exist for parsing and async work, but the most dangerous stale-write paths are now better owned and guarded.
- **Assessment:** improved, but not yet boring/reliable enough for effortless future growth.

### Suitability for future monitoring-app growth
- **Assessment:** Fair
- Good enough for more screens.
- Not good enough for richer fleet management, notifications, historical analytics, or more advanced automation without extracting ownership boundaries.

## G. Monitoring app quality assessment

### Session lifecycle robustness
- **Assessment:** Fair-to-good after fixes
- **Evidence:** reconnect/backoff exists, background grace exists, stale-result guards are improved, background expiry no longer poisons reconnect state.
- **Remaining weakness:** still needs real device validation for suspend/resume and rapid host switching.

### Authentication quality
- **Assessment:** Good
- **Evidence:** password auth, key auth, host-key prompts, and encrypted-key passphrase support now line up.
- **Remaining weakness:** no biometric gate, no SSH certificate UX, limited user-facing auth diagnostics.

### Host trust model
- **Assessment:** Good baseline
- **Evidence:** unknown-host trust prompt and mismatch alert exist; fingerprint normalization is now consistent.
- **Remaining weakness:** no dedicated trust-management screen.

### Secret handling
- **Assessment:** Fair
- **Evidence:** device storage uses Keychain and passphrases now flow correctly.
- **Remaining weakness:** simulator fallback is weak and there is no biometric policy.

### Metrics pipeline quality
- **Assessment:** Good
- **Evidence:** separation of fast/static/slow polling is thoughtful, with staggered feature pollers.
- **Remaining weakness:** parser/test coverage is absent.

### Parser robustness
- **Assessment:** Fair-to-good
- **Evidence:** broad coverage across procfs/systemd/docker with some fallback behavior.
- **Remaining weakness:** still untested and intentionally Linux/systemd-biased.

### Dashboard UX
- **Assessment:** Good
- **Evidence:** overview is glanceable, dense, and includes freshness cues.
- **Remaining weakness:** no dashboard customization and limited fleet-level drilldown.

### Multi-host usability
- **Assessment:** Fair
- **Evidence:** favorites and switching exist.
- **Remaining weakness:** no search, no folders/tags, no host-profile import/export, limited offline fleet workflows.

### Resilience / retry behavior
- **Assessment:** Fair
- **Evidence:** retry/backoff exists and task ownership is improved.
- **Remaining weakness:** still relies on a large central coordinator rather than host-scoped state machines.

### Debugging / observability
- **Assessment:** Fair
- **Evidence:** SSH logging is improved and safer after this pass.
- **Remaining weakness:** no redacted diagnostics export bundle or support-log surface.

### Release readiness
- **Assessment:** Improved, but not release-ready without native verification
- **Remaining blockers:** tests, native build verification, migration plan, stronger secret/runtime hardening.

## H. Dead code / duplication / complexity report

### Likely unused files / types / functions
- `SSHExecuting` in `SSHAbstractions.swift` appears unused.
- `UnimplementedSSHExecutor` appears unused.
- `SSHCommand.dockerImages(binary:)` appears unused.
- vendored `swift-nio-ssh` manifest declares `NIOSSHTests`, but the delivered package tree does not include a `Tests/` directory.

### Duplicated or repeated logic
- distro detection logic is repeated across onboarding and polling-related code.
- unit sanitization helpers exist in more than one location.
- connection banner / disconnected-state behavior is repeated across several screens.
- root-flow onboarding branching appears in more than one place.

### Over-engineered areas
- custom RSA / big-integer support is substantial for a repo with zero automated tests.
- live network streaming over a persistent SSH loop is powerful but expensive and must remain explicit and tested.

### Under-engineered areas
- tests
- previews
- versioned migration plan
- host search/grouping/tagging
- secret policy hardening
- accessibility coverage

### Misleading naming / abstractions
- `.keyData(keychainID:)` describes storage detail rather than user intent.
- `AppViewModel` is still effectively a god object despite file splits.
- root-flow ownership is duplicated between `ContentGate` and `RootTabView`.

## I. Test strategy report

### What is tested
- **Fact:** no app automated tests are present.
- **Fact:** no UI tests are present.
- **Fact:** no previews are present.
- **Fact:** CI added in this pass is build-only because fabricating unverified test targets here would be misleading.

### What is untested
- parser correctness:
  - section splitting
  - CPU/memory parsing
  - mounts
  - interfaces
  - services
  - journal events
  - docker containers/stats
  - capabilities
- auth correctness:
  - encrypted key import
  - wrong passphrase handling
  - library-selected key auth
  - edit-flow passphrase preservation
- trust correctness:
  - fingerprint normalization
  - mismatch handling
  - trust-store dedupe
- persistence:
  - metrics clear/delete/reset
  - host-delete cleanup
  - migration from legacy data
  - capability round-trip persistence
- lifecycle/concurrency:
  - host switching during seed/public-IP tasks
  - reconnect loops
  - background/foreground transitions
  - network stream start/stop lifecycle
- UI/integration:
  - onboarding
  - paywall gating
  - server detail editing
  - history export

### Highest-value tests to add next
1. encrypted private-key import/auth matrix
2. metrics clear/delete persistence regressions
3. fingerprint normalization/trust matching
4. parser suite with recorded Linux outputs
5. multi-host stale-write tests
6. background/reconnect smoke tests
7. onboarding/settings/history-export UI smoke tests

## J. Improvement roadmap

### Immediate remaining fixes
1. Add an app unit-test target and cover parser/auth/store regressions first.
2. Implement `VersionedSchema` and a migration plan.
3. Run native macOS/Xcode verification for Debug + Release + both schemes.
4. Harden simulator secret fallback with debug assertions and explicit release guarantees.
5. Remove duplicated helpers and dead SSH abstractions.

### Next feature additions
1. Host search, grouping, and tags.
2. Trusted-host management screen.
3. Diagnostic export bundle with redaction.
4. Threshold-based alerts / local notifications.
5. Host profile import/export.

### Architecture hardening steps
1. Extract `HostRepository`.
2. Extract `CredentialRepository`.
3. Extract `ConnectionController` per selected host.
4. Extract `PollScheduler`.
5. Enable stricter concurrency incrementally.

### 3-day stabilization plan
- Day 1: add test target, parser/auth/history tests, run CI builds.
- Day 2: verify onboarding/edit/import flows on simulator/device; verify trust/mismatch flows.
- Day 3: Release build/archive validation and accessibility pass on main screens.

### 2-week hardening plan
- add versioned schema + migration tests
- extract credential and host repositories
- add UI smoke tests for onboarding/settings/history export
- add trust-management screen
- deduplicate distro detection and sanitization helpers
- add redacted diagnostics export

### 6-week strategic improvement plan
1. Feature-modular monitoring architecture.
2. Fleet-first UX: search, groups, tags, offline host status, bulk actions.
3. Historical analytics: retention controls, lazy-loaded history, thresholds/anomaly surfacing.
4. Security maturity: biometric gating, trust-store management, release assertions around secret paths.
5. Operational depth: better service logs, top-process drilldown, richer container visibility, diagnostics bundles.

## Packaging notes for this deliverable
- Final distributable archive should exclude `.git`, checked-in build products, `.DS_Store`, `__MACOSX`, and backup files.
- Source, docs, vendored package sources, and the new CI workflow should be retained.
- A native Xcode/macOS verification pass is still required before App Store submission.
