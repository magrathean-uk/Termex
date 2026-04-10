# Codex review notes

Implemented the remaining `codex-plan.md` items on `codex/impl-2026-04-09`.

## Fixed

- Closed the changed-host-key duplicate window by treating the first trusted record as canonical and re-checking after the trust prompt before insert.
- Made forward lease tracking connection-specific so stale handles cannot act on a newer reused route, and stop/cleanup now clears all forward state on connection close.
- Restored `IdentitiesOnly` behavior: preferred keys stay first, but non-selected fallback keys are still offered when `IdentitiesOnly` is off.
- Fixed SSH config import parity:
  - IPv6 bind addresses now parse for local, remote, and dynamic forwards.
  - ProxyJump import now matches existing servers by `user@host:port`, not just a plain hostname.
  - IdentityFile matching now reuses imported keys by basename and falls back cleanly to config-derived key choice.
- Fixed archive known-host import so conflicting imported fingerprints are actually skipped instead of being inserted after logging.
- Added the requested safety comments around the known-host refetch and the bcrypt SHA512 callback thread-safety boundary.

## Tests added or updated

- `Packages/ConfigKit/Tests/ConfigKitTests/SSHConfigKitTests.swift`
- `Packages/SSHCore/Tests/SSHCoreTests/ForwardLeaseRegistryTests.swift`
- `TermexTests/SSHTrustAndConfigImportTests.swift`
- `TermexTests/RuntimeReliabilityTests.swift`

## Verification run

- `cd Packages/ConfigKit && swift test`
- `cd Packages/SSHCore && swift test`
- `xcodebuild test -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:TermexTests`
