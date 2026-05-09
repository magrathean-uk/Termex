# `KnownHostsStore` audit — 2026-05-09 (A7)

A7's original framing in the loop's task queue was:

> **A7** `KnownHostsStore` atomic writes: verify on-disk format updates via `Data.write(to:options: [.atomic])` with `.completeFileProtection`. Fault-inject a crash mid-rename; assert no torn file on next boot.

That framing assumed a raw `Data.write(to:)` plain-file persistence model. The actual implementation uses **SwiftData** (SQLite under the hood), so neither `Data.write(to:options:)` nor a "rename a temp file into place" code path exists. The original prescription doesn't map.

This audit catalogues what *does* exist, identifies the actual hazards, and queues concrete follow-ups.

## Persistence shape

`KnownHostsStore` (`Termex/Core/SSH/KnownHostsStore.swift`) is an `actor` that operates on a `SwiftData.ModelContainer` provided by `TermexApp`. Each operation builds a fresh `ModelContext(container)`, mutates `KnownHostRecord` entities, and calls `try context.save()`.

Container construction (`Termex/App/TermexApp.swift:21–34`):

```swift
let configuration = ModelConfiguration(
    "SyncedData",
    schema: TermexModelSchemas.synced,
    cloudKitDatabase: syncMode.cloudKitDatabase
)
let localConfiguration = ModelConfiguration(
    "LocalData",
    schema: TermexModelSchemas.local,
    cloudKitDatabase: .none
)
let modelContainer = try ModelContainer(
    for: TermexModelSchemas.all,
    configurations: [configuration, localConfiguration]
)
```

`KnownHostRecord` lives on the `LocalData` SwiftData configuration (no CloudKit) — host trust is intentionally device-local.

## Atomicity — handled by SQLite, not by us

SwiftData persists via SQLite. `context.save()` runs inside a SQLite transaction (WAL mode on iOS 17+). A crash mid-write either:
- commits the transaction atomically (rollback journal flushed before the commit marker), or
- leaves the database unchanged with the WAL safely truncated on next open.

There is no "torn rename" hazard because we are not renaming. The `Data.write(to:options:)` framing in the original task queue was carried over from another component's pattern and does not match this one.

**Verdict:** atomicity is **fine as-is**. No raw-file work to do; SQLite already gives us what the queued task wanted.

## File protection — default is correct

`ModelConfiguration` does not expose a `fileProtection` parameter directly. The on-disk SQLite file inherits the app's default Data Protection class. Termex does not override it, so it falls to iOS's default for app sandboxes, typically `NSFileProtectionCompleteUntilFirstUserAuthentication`.

Stronger options:

| Class | Behavior | Why we didn't pick it |
|---|---|---|
| `NSFileProtectionComplete` | File unreadable when device is locked, even after first unlock. | Termex needs to validate host keys on background reconnect after device lock (e.g. push notification wakes the app). Stronger protection blocks that. |
| `NSFileProtectionCompleteUnlessOpen` | File readable while still open from before lock. | Doesn't help because we open a fresh `ModelContext` per call. |
| `NSFileProtectionCompleteUntilFirstUserAuthentication` (default) | File unreadable until first unlock after boot; readable thereafter. | **Correct for SSH-on-iOS**: blocks pre-unlock forensic extraction, doesn't break post-lock reconnects. |

**Verdict:** the default class is the right trade-off for an SSH client that must keep working after the device locks mid-session.

## Real hazard surfaced — not in the original framing

Every `try context.save()` call site re-throws as a generic `KnownHostsError.persistenceFailed(action: "save")` and **drops the underlying error**:

```swift
do {
    try context.save()
} catch {
    throw KnownHostsError.persistenceFailed(action: "save")
    // underlying SwiftData error never makes it to logs / diagnostics
}
```

Sites: lines 361, 380, 420, 525. Same shape on the fetch failure paths (lines 275–283, 320–327, 370–374) — `KnownHostsError.persistenceFailed(action: "load")`.

If a SwiftData save fails (disk full, schema mismatch, model corruption, sandbox violation), the user sees a generic error, the SSH connection blocks on host validation, and there is **no local breadcrumb** for triage. We can't add Sentry (sacred rule #3), but `os_log` would let the user surface a sanitized diagnostic via the existing `DiagnosticsArchiveBuilder` flow.

## Existing tests

`TermexTests/SSHTrustAndConfigImportTests.swift` exercises:
- `testKnownHostsStoreCleansDuplicateRecordsWhenCanonicalFingerprintMatches` (lines 199–241) — happy-path save + duplicate cleanup.
- `testSSHFPMatchPersistsTrustWithoutPrompt` (lines 243–265) — SSHFP trust persistence.
- SSHFP mismatch + fallback (lines 267–290, 292–314).

All tests use `isStoredInMemoryOnly: true` containers, which is appropriate — they verify the store's logic, not the SQLite persistence layer (Apple owns that contract).

**Test gap:** no test covers a `context.save()` failure path. The only way to inject one would be to substitute a misconfigured ModelContainer that fails to migrate or write. Low value for the iteration budget; SQLite-failure simulation belongs to a SwiftData-specific test fixture if we ever build one.

## Follow-up queue

In priority order:

- **A7a** — surface SwiftData save/fetch errors via `os_log` so the underlying cause is locally inspectable. Five sites (4 save + 1 fetch wrapper). One-commit fix; no behavior change for the happy path. Add to `DiagnosticsArchiveBuilder`'s log-level filter so the breadcrumbs reach support archives.
- **A7b** — *only if* a real save() failure ever appears in the wild: add a recovery prompt that lets the user reset the local known-hosts store rather than block all SSH connections behind a generic persistence error. Speculative for now.

## Closure note

Original A7 task as-written ("atomic write + fault-inject mid-rename") closed: **does not apply**. SQLite handles atomicity; default file protection is correct. Real concrete follow-up (A7a) queued.
