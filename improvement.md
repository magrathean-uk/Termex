https://github.com/magrathean-uk/Termex

# Termex Improvement Plan

## Objective

Keep Termex reliable for real SSH work while making the app layer much less monolithic. The goal is not a redesign first. The goal is to make terminal, tmux-resume, trust, diagnostics, and release behavior easier to change without regressions.

## Current State

- The repo already has a strong modular base:
  - `Packages/SSHCore`
  - `Packages/TerminalKit`
  - `Packages/ConfigKit`
  - `Packages/AgentKit`
- The runbook and live-VM test story are ahead of most app repos. That is a real strength and should stay.
- Security and trust are explicit:
  - known-host validation
  - local-only secrets
  - diagnostics bundling
  - tmux-backed continuity
- There is also good reliability-oriented test intent in files like `TermexTests/RuntimeReliabilityTests.swift`.
- The app layer is still too concentrated in a few giant files:
  - `Termex/Features/Terminal/TerminalSessionViewModel.swift`
  - `Termex/Features/Servers/RootView.swift`
  - `Termex/Features/Settings/SettingsView.swift`
  - `Termex/App/ContentGate.swift`
- `TerminalSessionViewModel.swift` currently spans:
  - connection orchestration
  - trust prompts
  - tmux attach and reconnect
  - forward lifecycle
  - passphrase prompting
  - demo mode
  - status and diagnostics
  - background and resume handling
- `RootView.swift` mixes:
  - main list UI
  - route restore
  - auto-open logic
  - resumable session behavior
  - overlay state
  - edit and delete operations
- `SettingsView.swift` is not just a screen. It also carries settings models and app-settings behavior that should not live in one huge file.
- `ContentGate.swift` does more than gating. It also owns onboarding completion, demo seeding, startup maintenance, and server creation side effects.

## What To Keep

- Local package source-of-truth.
- Known-host validation and serialized trust prompts.
- Tmux resume as a core product promise.
- Demo mode with transport disabled.
- Diagnostics archive flow and bounded local retention.
- Live VM smoke and package test lanes.

## Key Opportunities

- Push more transport and session policy into smaller, testable units.
- Move UI-agnostic terminal and tmux behavior into `SSHCore` when it is truly reusable.
- Reduce singleton and coordinator sprawl at the app layer.
- Break the server root, settings, and content-gate files into explicit domain owners.
- Make release proof and live-VM evidence even more central to change acceptance.

## Priority Hotspots

- `Termex/Features/Terminal/TerminalSessionViewModel.swift`
- `Termex/Features/Servers/RootView.swift`
- `Termex/Features/Settings/SettingsView.swift`
- `Termex/App/ContentGate.swift`
- Any app-layer logic duplicated with `Packages/SSHCore`

## Prioritized Roadmap

### Phase 0: Clarify Contracts Before Refactor

- Write short contracts for the behaviors that cannot regress:
  - host-key prompt queue semantics
  - persistent tmux attach and reconnect policy
  - forward restore policy
  - route restore precedence
  - diagnostics bundle contents and retention
  - local-only secret handling
- Capture one proof matrix that every major refactor must preserve:
  - key auth
  - password auth
  - host trust accept and reject
  - tmux resume after app relaunch
  - changed host-key failure
  - diagnostics export

### Phase 1: Split Terminal Session Orchestration

- Break `TerminalSessionViewModel.swift` into smaller domain pieces. Good targets:
  - `TerminalConnectionCoordinator`
  - `TmuxRecoveryCoordinator`
  - `ForwardingController`
  - `TrustPromptBridge`
  - `TerminalDiagnosticsReporter`
  - `DemoTerminalAdapter`
  - `PassphrasePromptController`
- Any logic that is UI-agnostic and SSH-heavy should move toward `SSHCore`, not stay in the app target.
- Keep the screen behavior stable first. Do not rewrite terminal UX and session policy in the same pass.
- Add focused tests for extracted pieces before continuing.

### Phase 2: Decompose Root Navigation and Settings

- Split `RootView.swift` into:
  - route restore coordinator
  - active sessions list model
  - server list surface
  - workplace surface
  - tool hub
  - overlay handling
- Split `SettingsView.swift` by feature area and move non-view types into dedicated files.
- Keep route persistence and resume logic out of view bodies as much as possible.

### Phase 3: Make Startup and Gating Thin

- Reduce `ContentGate.swift` to gate decisions plus presentation only.
- Move:
  - startup maintenance
  - demo seeding
  - onboarding server creation
  - credential gap repair reporting
  into dedicated services or coordinators.
- Keep onboarding and paywall behavior deterministic and easy to prove in tests.

### Phase 4: Reliability and Operations Expansion

- Expand tests around:
  - reconnect budget
  - background pause and active resume
  - tmux attach failure fallback
  - route-restore precedence
  - diagnostics archive pruning
  - known-host queue cancellation and ordering
- Add more package-level tests when logic is transport or terminal specific.
- Keep the live VM matrix as the acceptance tool for behavior that mocks cannot prove.

### Phase 5: UX and Supportability

- Simplify server and workplace actions in the root surface.
- Make session restore behavior clearer to the user:
  - what will reconnect
  - what stays local
  - when tmux resume is expected
- Improve diagnostics share UX so the user sees scope before export.
- Reduce settings density and keep critical security and terminal controls easy to find.

### Phase 6: Security and Performance Hardening

- Audit every diagnostics path for:
  - transcript size bounds
  - secret redaction
  - known-host and keychain leakage
  - archive retention
- Profile terminal buffer growth and session event growth on long sessions.
- Verify no secret-bearing fields drift into SwiftData models or exported archives.

## Guardrails

- Do not weaken known-host enforcement.
- Do not break tmux resume for the sake of a cleaner refactor.
- Do not move device-local secrets into synced or persisted app data.
- Do not edit generated Xcode state unless the change explicitly requires it.
- Do not duplicate transport policy in both the app target and `SSHCore`.
- Keep demo mode transport-free.

## Acceptance Signals

- `TerminalSessionViewModel.swift` is no longer the single owner of all session behavior.
- `RootView.swift` and `SettingsView.swift` stop growing as universal app containers.
- Session policy is backed by focused tests plus live-VM proof.
- Diagnostics export remains bounded, redacted, and predictable.
- A new contributor can change one terminal or settings feature without touching a giant file.

## Good First Slices

- Extract tmux reconnect policy and forward lifecycle out of `TerminalSessionViewModel.swift`.
- Move non-view settings models and caches out of `SettingsView.swift`.
- Create a route-restore coordinator used by `RootView.swift`.
- Add one explicit proof checklist that must pass before merging any session-layer refactor.

## Output Required At End

- A full zip containing the updated source code, this improvement plan, and all implementation changes.
