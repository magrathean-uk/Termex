# SFTP File Transfer — Design

**Date:** 2026-04-28
**Status:** Approved (brainstorming complete; awaiting implementation plan)
**Owner:** Termex
**Scope:** Add native SFTP-based file transfer to Termex, terminal-first, no new SSH dependencies.

---

## 1. Goals and non-goals

### Goals

- Let the user upload local files into the directory where their terminal "is open at," via a `+` button that opens the system file picker.
- Let the user download a single remote file via a `↓` button (or `Cmd-Shift-D`) that uses the terminal's text selection as the path.
- Make transfers durable across terminal-tab close: a transfer outlives the tab it started in and lives at the server scope.
- Verify integrity end-to-end with SHA-256.
- Keep Termex's terminal-first identity intact: no file browser, no drag-drop, no Finder/Files-app provider.
- Match the project's existing posture (`improvement.md`): clean module boundaries, contracts before code, live-VM evidence, no growth of the already-overloaded `TerminalSessionViewModel`.

### Non-goals (v1)

- Resume of interrupted transfers.
- File browser drawer of any kind.
- Drag-and-drop in or out.
- Recursive directory transfer (use server-side `tar` as workaround).
- `chmod`, `chown`, symlink, hardlink, atime/mtime editing.
- Share extension, Files-app provider, macOS Services menu.
- scp legacy protocol fallback.
- Bandwidth limiting, scheduling, mirroring.
- New SSH dependencies. We stay on `swift-nio-ssh`.

---

## 2. User experience

### 2.1 Terminal chrome

Two icons appear in the terminal's existing chrome, sized and styled per `DESIGN.md` (rounded `md`, `surface-alt` background, `mono-sm` for path text):

- **`+` Upload** (SF Symbol `arrow.up.doc`).
- **`↓` Download** (SF Symbol `arrow.down.doc`).

Above them, a one-line cwd indicator:

```
📁 ~/projects/api      [+]  [↓]
```

When `remoteCWD` is `nil`, it reads `📁 ~/  ⓘ enable shell integration` — the ⓘ links to the integration installer (§5). The cwd indicator is shown only when the terminal session is connected and ready; it hides during reconnect/auth/loading.

A 2 pt progress strip is inset at the bottom of the terminal pane, visible only while transfers initiated *from this terminal* are running. Tapping the strip opens the Transfers sheet filtered to that server.

### 2.2 Upload flow

1. User taps `+`.
2. System file picker (Files on iOS, `NSOpenPanel` on macOS) opens.
3. User picks one or more files. (Picking a directory is disabled — out of scope per §1.)
4. If any file is ≥ 50 MiB, the pre-transfer warning sheet appears once for the whole batch (see §2.5). Suppressed if the user has previously checked "Don't show again."
5. Transfer is enqueued on the per-server engine. Transfers within a server run sequentially through the per-server SFTP session; transfers to different servers run independently.
6. Destination resolution:
   - If the terminal has a known `remoteCWD` (OSC 7 received in this session), files land there.
   - Otherwise files land in the SFTP-resolved `~/` (via `REALPATH(".")`) — and the picker confirmation surfaces this fallback explicitly so the user is never surprised.
7. Each file uploads sequentially within the batch (no in-batch parallelism).

### 2.3 Download flow

1. User taps `↓` or presses `Cmd-Shift-D`.
2. If the terminal has a non-empty selection, that selection is treated as the remote path. Relative paths are resolved against `remoteCWD` (or `~/` if unknown).
3. If the selection is empty, a one-field "Remote path to download" sheet appears — text input only, no browsing.
4. If the path resolves to a directory, the transfer is refused with: *"Termex downloads single files only. To grab a directory, run `tar -cf archive.tar dir/` on the server first."*
5. Local destination:
   - macOS: writes to `~/Downloads/`.
   - iOS: writes to a temp location, then presents a "Save to Files…" sheet on success.
6. Existing local file → overwrite prompt (§2.4).

### 2.4 Overwrite policy

Whenever a transfer would clobber an existing file (remote for upload, local for download), a modal sheet appears, serialized through a coordinator that mirrors `KnownHostsPromptCoordinator`'s pattern:

```
A file named "deploy.zip" already exists on prod-1 in ~/builds/.

  [ Overwrite ]   [ Rename to deploy (1).zip ]   [ Cancel ]

  ☐ Apply to all 4 remaining files in this batch
```

Rules:

- "Apply to all" propagates the choice within a single batch only — never across batches.
- The checkbox is hidden when the batch contains one file.
- No "always overwrite" preference. Destructive defaults are not configurable in v1.

### 2.5 Liveness warning sheet

Shown once per qualifying upload (≥ 50 MiB), suppressible per-app via "Don't show again":

```
Uploading bigfile.tar.gz (1.2 GB) to prod-1.

Keep Termex open until it finishes. Transfers cannot resume in this
version — backgrounding (iOS) or quitting (macOS) will cancel them.

  [ Upload ]   [ Cancel ]   ☐ Don't show this again
```

The 50 MiB threshold is a constant in the engine, not exposed in settings.

### 2.6 Toolbar transfer badge

A pill in the main app toolbar, visible only when one or more transfers are active:

- **One active transfer:** pill is a determinate progress bar filled left-to-right with the transfer's percentage. `[⇅▓▓▓░░░░░  37%]`.
- **Multiple active transfers:** aggregate progress (sum of bytes done across all running transfers ÷ sum of bytes total) with the count overlaid: `[⇅▓▓▓▓▓░░░  3]`.
- **Zero active:** the pill is absent.
- Fill color: `colors.primary` (DESIGN.md green). Track: `colors.surface-alt`.
- Tapping opens the Transfers sheet.

### 2.7 Transfers sheet

Modal sheet on iOS, popover on macOS. Lists active and recent (capped at 50) transfers, grouped by server when more than one server has activity.

Visual states (each transfer shows exactly one):

| State | Indicator | Controls |
|---|---|---|
| `running` | progress bar, byte counter | Cancel |
| `completed-verified` | green check, "verified" | Reveal in Finder / Save to Files |
| `completed-unverified` | yellow warning, "unverified" | Re-verify |
| `failed` | red, reason text | Retry |
| `cancelled` | muted | Retry |

Active section sorts by start time descending; Recent caps at 50 with FIFO eviction.

### 2.8 Out of UI

Explicitly *not* added: dock badge counts (macOS), app icon badge counts (iOS), per-transfer settings (chunk size, parallelism), reordering, prioritization, ETA estimation in seconds (only percentage), global throughput graphs.

---

## 3. Architecture

### 3.1 Module map

```
Packages/
  SSHCore/Sources/SSHCore/SFTP/                  ← new
    SFTPClient.swift            — public API: upload, download, stat, realpath, etc.
    SFTPSession.swift           — subsystem channel, request/response correlator (actor)
    SFTPProtocol.swift          — wire types and packet encoding (RFC draft 02, v3)
    SFTPHandle.swift            — open-handle lifecycle, RAII close
    SFTPErrors.swift            — typed errors mapped from SSH_FX_* status codes
    SFTPPacketCodec.swift       — ByteToMessageDecoder + MessageToByteEncoder

  TerminalKit/Sources/TerminalKit/
    OSC7Parser.swift            — parse \e]7;file://… \a; expose currentRemoteCWD
    ShellIntegrationSnippet.swift — canned bash/zsh/fish snippet text + installer logic

Termex/Core/Transfer/SFTP/                       ← new (sibling to existing TermexArchiveTransfer.swift)
  TransferEngine.swift          — per-server actor; queues, runs, persists transfers
  TransferRecord.swift          — SwiftData model: id, server, kind, src, dst, state, bytes, hash
  TransferStore.swift           — SwiftData persistence + recent-transfers cap
  IntegrityVerifier.swift       — post-transfer SHA-256 via server `sha256sum`
  OverwritePolicy.swift         — prompt coordinator (mirrors KnownHostsPromptCoordinator)
  LivenessGuard.swift           — macOS quit-confirm; iOS foreground-only enforcement

Termex/Features/Transfers/                       ← new feature module
  TransferToolbarBadge.swift    — pill with progress fill
  TransfersSheet.swift          — active + recent list, per-server grouping
  TransferRowView.swift         — progress, controls per state
  UploadPickerCoordinator.swift — + button → system picker → enqueue
  DownloadCoordinator.swift     — ↓ button / Cmd-Shift-D → resolve selection → enqueue
  ShellIntegrationOfferSheet.swift — onboarding for OSC 7 install
```

### 3.2 Layer boundaries

- **`SSHCore/SFTP`** is the *only* place that knows the SFTP wire protocol. Depends only on NIOSSH and NIOCore. No app types leak in. Testable in isolation.
- **`TerminalKit/OSC7Parser`** lives with the terminal emulator because parsing escape sequences is its job. Parsed cwd is exposed as a published property on the terminal screen state.
- **`Core/Transfer/SFTP/TransferEngine`** is a per-server actor that owns the SFTP session for that server and serializes all operations on it. App-layer policy (overwrite, integrity, persistence, liveness) lives here, not in SSHCore.
- **`Features/Transfers`** is presentation only — observes engine state, never reaches into SFTP types.

### 3.3 Integration with existing code

- `TransferEngine` acquires an SFTP session by asking the existing `SSHClient` (per-server, already authenticated) to open an SFTP subsystem channel. **No second connection, no second auth, no second known-host check.**
- `TransferRecord` rows are persisted via SwiftData alongside existing app data, so recent-transfer history survives app restart.
- Overwrite prompts route through a coordinator following the exact pattern of `KnownHostsPromptCoordinator` — `improvement.md` flagged that pattern as worth keeping.
- `TerminalSessionViewModel` gains exactly one new published property, `remoteCWD: String?`, and forwards toolbar button taps to `UploadPickerCoordinator` / `DownloadCoordinator`. **No transfer logic in the view model.** `improvement.md` specifically called the VM out as monolithic; we do not make it worse.

---

## 4. SFTP protocol layer

### 4.1 Version

We implement **SFTP version 3** (draft-ietf-secsh-filexfer-02). It is the universally deployed version in OpenSSH. We refuse versions other than 3 with a clear error; we do not negotiate down to v1/v2 or attempt to use v4–v6 features.

### 4.2 Channel setup

1. Open an SSH `session` channel on the existing NIOSSH connection.
2. Send a `subsystem` request with name `sftp`.
3. On rejection, surface `SFTPError.subsystemUnavailable` with a hint that SFTP may be disabled on the server.
4. Send `SSH_FXP_INIT` with version 3.
5. Receive `SSH_FXP_VERSION`; if not 3, fail with `SFTPError.unsupportedVersion(received:)`.

### 4.3 Wire framing

- 4-byte length prefix per packet.
- `SFTPPacketDecoder: ByteToMessageDecoder` and `SFTPPacketEncoder: MessageToByteEncoder` are added to the child channel pipeline downstream of NIOSSH's session-channel handler.

### 4.4 Packet types (v1 surface)

| Packet | Used for |
|---|---|
| `INIT` / `VERSION` | Session establishment |
| `OPEN` / `CLOSE` | Open and release file handles |
| `READ` / `WRITE` | Bytes |
| `LSTAT` / `FSTAT` / `STAT` | Pre-flight checks |
| `REALPATH` | Resolve `.` → home dir for fallback |
| `REMOVE` | Cleanup of `.termex-tmp-…` on cancel/failure |
| `RENAME` | Atomic finalize from tmp → final path; "Rename" overwrite choice |
| `STATUS` | All response status codes |

We do **not** implement: `MKDIR`, `RMDIR`, `OPENDIR`, `READDIR`, `SETSTAT`, `FSETSTAT`, `READLINK`, `SYMLINK`, extension packets. They are not needed for the v1 surface; adding them later is a contained change.

### 4.5 Concurrency

- One SFTP session per server. The session is an `actor`; all wire I/O is serialized through it.
- Throughput is achieved by pipelining: multiple in-flight `READ`/`WRITE` requests against a single open handle.
- Tunables (constants in `SFTPClient`, **not** user-exposed):
  - **In-flight window:** 32 outstanding requests.
  - **Chunk size:** 32 KiB.
  - These match OpenSSH's defaults; revisit if benchmarks suggest otherwise.

### 4.6 Request/response correlation

Each request carries a `request-id: UInt32`. `SFTPSession` holds a `[UInt32: CheckedContinuation]` map.

Cancellation: when a Swift task is cancelled, we cancel its continuation locally and stop reading the corresponding response. We **always** issue `CLOSE` for any open handle owned by the cancelled task. Server-side handle leaks are non-negotiable to prevent.

### 4.7 Error mapping

Every `SSH_FX_*` status code maps to a typed Swift error. The complete v3 set:

| Code | Swift error |
|---|---|
| `SSH_FX_OK` | (success — not an error) |
| `SSH_FX_EOF` | `.endOfFile` |
| `SSH_FX_NO_SUCH_FILE` | `.noSuchFile(path:)` |
| `SSH_FX_PERMISSION_DENIED` | `.permissionDenied(path:)` |
| `SSH_FX_FAILURE` | `.serverFailure(message:)` |
| `SSH_FX_BAD_MESSAGE` | `.badMessage` |
| `SSH_FX_NO_CONNECTION` | `.noConnection` |
| `SSH_FX_CONNECTION_LOST` | `.connectionLost` |
| `SSH_FX_OP_UNSUPPORTED` | `.operationUnsupported` |

---

## 5. OSC 7 cwd tracking and shell integration

### 5.1 Parser

Add OSC 7 to TerminalKit's existing escape-sequence dispatch:

- Format: `ESC ] 7 ; file://<host>/<percent-encoded-path> BEL` (also accept `ST` = `ESC \` as terminator).
- Parser is purely syntactic: extracts and percent-decodes the path. Does not validate existence (would race).
- Hostname in the URI is informational; we trust the channel, not the URI string.
- Exposes `@Published var remoteCWD: String?` on the terminal screen state. `nil` means "no OSC 7 seen yet" — distinct from "received empty path."

### 5.2 Shell integration installer

A new pane in onboarding/settings: *"Termex can drop uploads into your terminal's current directory. Install a small snippet in your remote shell rc to enable."*

Two paths, mirroring the existing tmux-integration UX shape:

- **Auto-install:** Termex appends a one-shot snippet over an exec channel, idempotently (guarded by a `# termex-osc7-v1` marker line). Auto-detects the user's shell from `$SHELL`; lets the user pick which rc to touch (`~/.zshrc`, `~/.bashrc`, `~/.config/fish/config.fish`).
- **Copy-paste:** show the snippet in a code block with a "Copy" button.

The integration is **per-server**, not global on the user's machine. We probe on first connect (`stat ~/.zshrc` + grep marker over an exec channel) and offer it as a one-time prompt the user can dismiss-forever per server.

### 5.3 Snippets

```bash
# zsh — appended to ~/.zshrc
# termex-osc7-v1
precmd() { printf '\e]7;file://%s%s\a' "$HOST" "$PWD" }
```

```bash
# bash — appended to ~/.bashrc
# termex-osc7-v1
PROMPT_COMMAND='printf "\e]7;file://%s%s\a" "$HOSTNAME" "$PWD"'"${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
```

```fish
# fish — appended to ~/.config/fish/config.fish
# termex-osc7-v1
function __termex_osc7 --on-event fish_prompt
    printf '\e]7;file://%s%s\a' (hostname) "$PWD"
end
```

### 5.4 Fallback

- At SFTP session open we always `REALPATH(".")` and cache the result as the home dir.
- If the user hits `+` before any OSC 7 has arrived, the picker confirmation reads: *"Upload to `~/` (current directory not detected — [Set up shell integration])."*
- Inside interactive programs (vim, less, ssh-into-another-host) prompts don't fire and OSC 7 won't update — the displayed cwd is whatever the last prompt told us. We display the path right above the picker confirmation so the user always sees what they're committing to before tapping Upload.

### 5.5 tmux compatibility

tmux passes OSC 7 through only with `set-option -g allow-passthrough on` plus appropriate `terminal-features` configuration. The integration installer's help references this; the tmux-integration docs gain a one-liner.

---

## 6. Liveness, integrity, and the no-resume contract

### 6.1 No resume

A failed transfer leaves no `.partial` for next time. Cleanup is part of the contract:

- **Upload** writes to a temp path on the server: `<dst>.termex-tmp-<uuid>`. On success we issue `RENAME` to the final path. On failure or cancel we issue `REMOVE` on the tmp before tearing the session down. If we cannot (connection already dead), the tmp file remains — but it has a clearly marked, prefix-scoped name the user can sweep. **The destination is never clobbered.**
- **Download** mirrors this locally: writes to `Downloads/<file>.termex-download` and atomically renames on success.

### 6.2 Integrity via SHA-256

CRC is fine for accidental flips on a tape drive; it is not the right primitive for "did this file arrive correctly." We use SHA-256 (`swift-crypto`, already present).

Flow for both directions:

1. Hash the file as bytes flow (incremental `SHA256.Hashing` — no second pass over local data).
2. After `CLOSE` returns success, open a brief exec channel and run `sha256sum -- <path>`.
3. If `sha256sum` is absent, fall back to `shasum -a 256 -- <path>` (BSD/macOS-style).
4. Compare:
   - **Match:** rename tmp → final, mark `completed-verified`.
   - **Mismatch:** leave tmp in place, mark `failed/integrityMismatch`. Do not touch destination.
   - **Neither tool available:** mark `completed-unverified` with a yellow indicator. Do not silently call it green.

### 6.3 Liveness — macOS

While any transfer is active:

- The app refuses to quit silently. `applicationShouldTerminate` and the dock-quit path route through a confirm sheet: *"A transfer is in progress. Quit anyway? This will cancel it."*
- We call `ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "File transfer in progress")` to keep the system awake. App nap is suspended.

### 6.4 Liveness — iOS

- Transfers run **foreground only.**
- On backgrounding with an active transfer, request `UIApplication.beginBackgroundTask` (≈ 30 s) to attempt graceful completion of the *current chunk* and a clean `CLOSE` + `REMOVE` of the tmp file.
- The 30 s window is reserved for cleanup, not for finishing big chunks. The transfer cancels with no orphan on the server.
- The Transfers sheet shows a banner: *"Transfers run while Termex is open. Backgrounding will cancel them."*

### 6.5 Pre-transfer warning

For uploads ≥ 50 MiB, the warning sheet from §2.5 shows once per qualifying upload, suppressible per-app via UserDefaults.

---

## 7. State machine

`TransferRecord.state` is exactly one of:

```
queued → running → completed-verified
                 → completed-unverified
                 → failed (with reason)
                 → cancelled
```

There is no `paused` and no `resuming`. After app termination, any record left in `running` is migrated on next launch to `failed/appTerminated` so the Transfers sheet history is always honest.

`failed` reasons we surface:

- `appTerminated`
- `connectionLost`
- `permissionDenied`
- `noSuchFile`
- `integrityMismatch`
- `serverFailure(String)`
- `subsystemUnavailable`
- `userCancelled` (separate from `cancelled` only conceptually — represented as the `cancelled` state)

---

## 8. Testing strategy

Tests are organized in concentric rings; each ring's failure mode is distinct and localized.

### 8.1 Ring 1 — Protocol unit tests
Location: `Packages/SSHCore/Tests/SSHCoreTests/SFTP/`

- Encode/decode round-trips for every wire packet type in §4.4.
- Status-code mapping: every `SSH_FX_*` value maps to the correct typed error.
- Request-ID correlation: drive the session actor with scripted byte streams; verify continuations resolve to the right requesters and out-of-order responses don't cross-pollinate.
- Cancellation: cancel a pending request mid-flight; confirm Swift task cancels promptly, and `CLOSE` is still issued for any open handle owned by the task.

No network, no NIOSSH, runs in milliseconds.

### 8.2 Ring 2 — Live SFTP tests against the QEMU VMs
Location: `Packages/SSHCore/Tests/SSHCoreSFTPTests/`

A new test target. Skipped automatically if VMs aren't reachable (probe `127.0.0.1:42231` etc. with a short timeout); fails loudly in `run_full_feature_gate.sh` if the VMs *should* be reachable but aren't.

Coverage matrix (each test runs against **at least debian + fedora** because Debian uses external `sftp-server` and Fedora uses `internal-sftp` — different code paths server-side. Alma and openSUSE run in the full feature-gate lane):

- Connect, open SFTP subsystem, INIT/VERSION negotiation, REALPATH(`.`).
- Upload 0-byte file (edge case: many real bugs hide here).
- Upload 1 MiB, 16 MiB, 100 MiB. Verify SHA-256 server-side via `sha256sum` matches local.
- Download same sizes back; verify SHA-256 matches.
- Upload to existing path → exercise overwrite (Overwrite, Rename, Cancel).
- Upload, then forcibly close the channel mid-write → confirm `.termex-tmp-…` is the only artifact, destination is untouched.
- Upload to a path the user can't write (e.g., user1 → `/etc/foo`) → clean `permissionDenied` error, no orphan tmp.
- STAT on missing path → `noSuchFile`.
- Filenames with spaces, UTF-8, `'`, `"`, leading dots — all round-trip.
- Concurrent: two SFTP sessions to same server simultaneously, transfers in parallel, no deadlock or corruption.
- Integrity-mismatch path: deliberately corrupt one byte mid-upload, confirm post-transfer hash check detects, transfer is marked `failed/integrityMismatch`, destination is not renamed from tmp.

### 8.3 Ring 3 — App-layer integration tests
Location: `TermexTests/Transfer/`

SFTP mocked at the `SSHCore/SFTP` boundary (so they're fast and deterministic):

- Engine state machine: queued → running → verified, queued → running → failed, queued → cancelled.
- Persistence round-trip: enqueue, kill the test process, restart, confirm record is migrated to `failed/appTerminated`.
- Overwrite coordinator: serialized prompts, "apply to all" propagation, no batch leaks across batches.
- Liveness: macOS quit attempt during active transfer triggers confirm sheet; iOS background notification cancels active transfers and cleans tmp.
- 50 MiB warning sheet: shown on first qualifying upload, suppressed when "Don't show again" is toggled.

### 8.4 Ring 4 — UI tests
Location: `TermexUITests/Transfer/`

Golden paths only:

- Tap `+` → picker appears (mocked selection).
- Tap `↓` with a selected path → download flow starts.
- Tap `↓` with no selection → one-field sheet appears.
- Open Transfers sheet, confirm progress bar advances, confirm Verified badge appears at completion.
- Toolbar pill renders and updates with progress.

Marketing screenshot lane: add one screenshot with the Transfers sheet open showing a healthy mix of states.

### 8.5 Live-VM smoke in `run_full_feature_gate.sh`

Add a step:

- Boot/probe each VM.
- Run `SSHCoreSFTPTests` against all four; gate the release on green.
- Add an "SFTP" section to the existing release-proof artifact, including upload time, throughput, and verify time per VM, so throughput regressions are visible at a glance.

### 8.6 Out of test scope

- We do not test against Citadel, OpenSSH `sftp` CLI, or any other reference impl head-to-head — the oracle is `sha256sum` of the transferred bytes, which is sufficient.
- We do not fuzz the SFTP wire format. Encode/decode round-trip tests in Ring 1 catch realistic bugs; revisit if a real-world report suggests otherwise.

---

## 9. Implementation order

The whole feature is one coherent unit — there is no "phase 1" that ships independently. But implementation order matters for catching problems early. Each step lands green on `main` before the next starts.

1. **OSC 7 in TerminalKit** — parser, `remoteCWD` published property, unit tests. No UI consumers yet.
2. **Shell integration installer** — settings pane, snippet generator, per-server "offer once" persistence. With (1) in place, cwd updates flow end-to-end against the test VMs *before* any SFTP code exists.
3. **`SSHCore/SFTP` protocol layer** — channel setup, packet codec, session actor, all in-scope packet types. Ring 1 + Ring 2 green is the gate.
4. **`Core/Transfer/SFTP` engine** — per-server actor, `TransferRecord` persistence, `IntegrityVerifier`, `OverwritePolicy`, `LivenessGuard`. Ring 3 green is the gate. SwiftData migration for the new model lands here.
5. **`Features/Transfers` UI** — toolbar pill (with progress fill), Transfers sheet, overwrite sheet, warning sheet, terminal cwd indicator with `+`/`↓` buttons, 2 pt terminal progress strip. Ring 4 + marketing screenshot.
6. **`run_full_feature_gate.sh` integration** — SFTP smoke step, SFTP section in release-proof artifacts.

PR descriptions follow the existing `improvement.md` pattern: short contracts, live-VM evidence, no app-layer logic creeping into SSHCore.

---

## 10. Documentation deliverables

- `docs/file-transfer.md` covering: how upload/download works, what shell integration does and how to install/uninstall, the no-resume promise, the `.termex-tmp-…` cleanup rule, integrity and what `unverified` means.
- A note in `CLAUDE.md` / `DESIGN.md` about new subsystem boundaries (where SFTP lives, what owns transfer state, why `TerminalSessionViewModel` still doesn't gain transfer logic).
- Tmux-integration docs gain a line about `allow-passthrough` for OSC 7.

---

## 11. Risk register

- **NIOSSH child-channel pipeline ordering.** If our framer is installed before NIOSSH's session-channel handler finishes setup, framing breaks. Session-open path needs explicit promise sequencing.
- **macOS quit override.** `NSApplicationDelegate.applicationShouldTerminate` interactions with the existing diagnostics flush hook need to play nicely — must not double-prompt.
- **iOS background-task budget.** The 30 s window must be spent on `CLOSE` + `REMOVE`, not on finishing big chunks. Test under `BackgroundTasks` simulation.
- **OSC 7 inside tmux.** Verify against a tmux session on each VM, not just bare shells. The integration installer's "test it now" affordance should exercise this path.
- **`sha256sum` absence.** All four test VMs have it; production servers vary (Alpine without coreutils, BusyBox, embedded). The `shasum -a 256` fallback handles macOS/BSD; the `unverified` state handles the rest. UI for `unverified` must be unambiguous, not scary.
- **SwiftData migration.** Adding `TransferRecord` is a schema change. The migration is additive (new entity), but must ship behind the existing app-data maintenance path so first-launch after upgrade doesn't surprise users.

---

## 12. Definition of done

- All four rings of tests green locally and in the live-VM lane.
- `run_full_feature_gate.sh` passes against all four VMs with the SFTP smoke step included.
- Upload/download round-trip verified by SHA-256 for files of size 0, 1 MiB, 16 MiB, 100 MiB, against debian + fedora + alma + opensuse.
- Overwrite, cancel, and integrity-mismatch paths each demonstrably produce no orphan destination file.
- `TerminalSessionViewModel` line count does not increase by more than the addition of `remoteCWD` plus button forwarding (no transfer logic creep).
- Release-proof artifact contains an SFTP section with throughput per VM.
- User-facing docs (`docs/file-transfer.md`) shipped.
