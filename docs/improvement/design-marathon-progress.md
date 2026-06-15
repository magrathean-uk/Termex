# Design marathon — progress log

Goal (set 2026-06-13): over ~36h, make Termex better, more reliable, more useful,
and **mainly make the design much better**. Validate each batch with build + tests
and screenshot verification (simctl). Keep the tree green. Resume ~30 min after any
interruption.

Screenshots live in `/tmp/termex-shots/`. Launch hooks for visual verification
(DEBUG only): `-TERMEX_UI_TEST_DEMO_ROOT`, `-TERMEX_UI_TEST_FORCE_FREE`,
`-TERMEX_UI_TEST_OPEN_PAYWALL`, `-TERMEX_UI_TEST_OPEN_DEMO_TERMINAL`,
`-TERMEX_UI_TEST_SKIP_LOCAL_NETWORK_PROMPT`.

## Done (batch 1) — verified light + dark, 234 app tests green
- **Design tokens** (`AppDesignSystem.swift`): brand accent (light/dark asset),
  `Brand.gradient`/`heroGradient`, softer radii (card 18, control 14, tile 22),
  `Elevation` shadow tokens.
- **Dashboard hero** (`DashboardHeroView.swift`): gradient-glass tile, rounded
  numeral metric tiles (color-coded when live), Quick Connect (glassProminent) +
  Tailnet (glass). Replaces the flat 4-number row.
- **Demo-mode chip**: branded glass card with accent icon.
- **Onboarding**: brand-glow behind hero icon; primary "Set up server" is now a
  brand-gradient glass button (was flat black pill).
- **Primary button style**: accent gradient glass (was inverted black/white).
- **Paywall**: pricing card → brand gradient glass + accent stroke; verified.
- **Transfer row**: dropped raw serverID; remote path shown monospaced.
- **Server list**: `.searchable` + sort menu (Name/Host, persisted) — new usefulness.

## Done (batch 2) — 241 app tests green
- **Dynamic Type**: hero metrics + buttons single-line scale (no mid-word
  hyphenation) at accessibility-XL; verified.
- **Iconified navigation**: Workspace / Tools / Settings rows now have leading
  SF Symbols (scannable list); verified on root.
- **Add Server form / Transfers empty state**: verified clean + consistent.
- **Snippet `{{placeholder}}` expansion**: `SnippetPlaceholders` pure parser
  (7 unit tests) + `SnippetFillSheet`; wired into the snippet picker via a
  transient substituted snippet. Send-path is the picker `onSelect` route.

## Done (batch 3) — 245 app tests green
- **Server favorites / pin**: additive `ServerProfile.isFavorite` (CloudKit-safe
  default); pinned servers sort to the top with a star; pin/unpin via context
  menu + leading swipe. Ordering extracted to pure `ServerListOrdering`
  (+4 unit tests). Demo server seeded favorited.
- Consolidated server sort onto `ServerListSortKey` (removed duplicate enum).

## Done (batch 4) — 251 app tests green
- **Transfer speed + ETA**: pure `TransferRateEstimator` (EWMA, +6 unit tests) +
  thread-safe `RateBox`; engine feeds it from the progress checkpoint and writes
  `@Transient bytesPerSecond`/`etaSeconds` onto the record; transfer row shows
  "N MB/s · ~M left" while running.

## Done (batch 5) — Settings screen
- Verified Settings via a DEBUG `-TERMEX_UI_TEST_OPEN_SETTINGS` sheet hook. It is
  already a clean, well-grouped form (terminal-preview card, font/scheme/renderer,
  extra keys, bell, links). No rework needed; softer radii apply. Left as-is.

## Done (batch 6) — 254 app tests green
- **Last-connected → "Recent" sort**: `LastConnectedStore` (device-local
  UserDefaults, `@unchecked Sendable`, +3 tests); recorded on connect in
  `SessionStore.updateConnectionStatus`; `ServerListOrdering` gained a `.recent`
  key (favorites first, then most-recent, never-connected last) via an injected
  recency lookup. Sort menu now offers Name / Host / Recent.

## Done (batch 8) — reliability: SFTP decoder hardening
- **DoS fix** (`SFTPProtocol.swift`): NAME-packet decoder reserved capacity from
  an attacker-controlled `count` (up to `UInt32.max` ≈ 4 billion) → potential OOM
  on a malicious/garbled server reply. Clamped to
  `reserveCapacity(min(Int(count), buffer.readableBytes))`.
- **Adversarial coverage** (`SFTPDecoderHardeningTests.swift`, +7 tests): empty /
  partial-length / zero-length / oversized-length frames, unknown packet type,
  huge NAME count, truncated STATUS message — all reject cleanly, none
  over-allocate. Full SSHCore suite green.

## Next candidates (priority order)
1. Settings / EditServer deeper polish if warranted (needs simulator control).
2. More reliability backlog from the earlier audit not yet landed.
3. Empty-state & error-surface design polish (screenshot-verifiable).

## Session cadence note
Batches 1–10 done and green (app build + TermexTests + SSHCore 77 tests, 0 failures;
batch 8 added 7 decoder-hardening tests). Deeper-screen interactive design
verification still blocked on the shared simulator-control resource; using build +
launch-hook screenshots + native-component swaps where possible. Resume ~30 min
later to continue.

## Done (batch 9) — empty-state & error-surface polish
- **SSH error text correctness** (`SSHErrorView.swift`): the "Algorithm Mismatch"
  diagnostic listed only AES-GCM ciphers + curve25519/ecdh — stale since AES-CTR
  landed. Updated to the real capability set (aes256/128-gcm, aes256/128-ctr with
  hmac-sha2-256/512-etm) so the message no longer misstates what we support.
- **Snippets empty state** (`SnippetsView.swift`): replaced the lone gray
  `Text("No snippets yet…")` list row — the one surface that broke the app's
  `ContentUnavailableView` convention and was a dead-end — with a proper
  `ContentUnavailableView` (icon + description + "Add Snippet" action button).
  Search-no-match now shows `ContentUnavailableView.search`.

## Done (batch 10) — Keys / Certificates / Known Hosts list polish
- **Empty-state consistency**: replaced the last two bare gray-text dead-ends —
  `KeysView` ("No keys imported.") and `CertificatesView` ("No certificates
  imported.") — with proper `ContentUnavailableView`s carrying icon, description,
  and primary actions (Keys → Generate / Import; Certificates → Import). Every
  empty surface in the app now uses the same native component + an actionable CTA.
- **Known Hosts rows**: swapped the hand-rolled `VStack` (non-truncating caption
  fingerprint, ad-hoc fonts) for `TermexRowLabel`, so host:port / keyType •
  fingerprint / added-date use the shared typography with middle-truncated
  fingerprints — matching the Keys/Certificates rows. App build + TermexTests green.

## Notes
- swift-crypto lacks public Poly1305 → chacha20-poly1305 still blocked.
- **ML-KEM post-quantum kex (old task #19) never actually landed** — not present in
  `bundledKeyExchangeImplementations`; blocked by swift-crypto (no public ML-KEM),
  same class of blocker as Poly1305. The task tracker marked it done prematurely.
  Current kex set: curve25519-sha256 (first), ecdh-sha2-nistp256/384/521.
- iPad NavigationSplitView still deferred (load-bearing nav; needs interactive verify).
