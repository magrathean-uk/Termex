# iOS 27 check (18-19 Nov 2026)

Xcode 27.2, iOS 27.2 simulator (iPhone 17 Pro Max, headless). Deployment target stays iOS 26.0.

## Result

**Builds and runs on iOS 27: yes.**

- App, widgets and tests build with no errors.
- Package tests (SSHCore, TerminalKit, ConfigKit, AgentKit): all pass.
- App unit tests: 296 of 299 pass. The 3 StoreKit purchase tests fail on a fresh simulator (see "Left").
- UI tests: all run tests pass after two test fixes (10 skipped by design: live SSH fixtures).
- Main screens walked and captured in light and dark mode.

## Fixed (on main)

| Commit | What |
|---|---|
| `313cd01` | Added `NSFaceIDUsageDescription` (App Lock could not use Face ID without it). Added the System Boot Time reason (`35F9.1`) to the privacy manifest for SFTP progress timing (App Store blocker). Replaced deprecated SwiftUI calls: `disableAutocorrection`, `MagnificationGesture`, `toolbar(.hidden, for:)`. |
| `efac7ba` | Screenshot UI test followed a stale onboarding route; fixed. |
| `7a38360` | Add-server UI test was blocked by iOS 27's later "Save Password?" prompt; test now dismisses it. |
| (this commit) | Terminal Actions sheet clipped its heading at the fixed 410 pt height; now scrollable with medium/large heights. |

## Left, with recommendation

| Item | Recommendation |
|---|---|
| 3 StoreKit tests fail with Sandbox `noAccount` on a fresh iOS 27.2 simulator (test environment, not the app). | Leave. Re-run once from Xcode with `Products.storekit` active before the next release. |
| iPad multi-window: backgrounding one window locks/suspends sessions in another (`ContentGate.swift:98`, `RootView.swift:589`). | Fix in a later release; iPad-only, medium-sized change. |
| SFTP background time is requested only after the app is backgrounded (`LivenessGuard.swift:35`). | Fix in a later release: request it when a transfer starts. Medium. |
| Live Activity keeps showing old numbers when stale (`TermexWidgetsBundle.swift:14`). | Small polish; do with the next widget change. |
| Deprecations that still work: MetricKit crash diagnostics, Shortcuts `openAppWhenRun`, `NetService`, `statusBarHidden`, `.roundedBorder`, `alert(item:)`, view-less haptics, old `URL` path APIs. | Leave for now; batch into one clean-up when iOS 26 support is dropped. |
| Live Activity / Dynamic Island not captured. | Check by hand on a device when next touching widgets. |

## UI/UX on iOS 27

Screenshots: `~/dev/machine/records/termex/ios27-screens/{light,dark}/iPhone17ProMax/` (index: `result.md` there).

| Screen | What looks wrong or dated | Recommendation |
|---|---|---|
| Terminal Actions sheet | Heading clipped (fixed). Sheet forces its own corner radius and an almost opaque dark background instead of the iOS 27 glass sheet. | Let the system sheet style show (remove the overrides). G's call: keeps the terminal look vs native glass. |
| Command Palette, transcript search | Solid dark backgrounds override the system glass bar and sheet. | Same choice as above; recommend native glass. |
| Workspace | Opens on an almost entirely black empty state even in light mode. | Show a short hint and use the system background when no session is open. |
| Onboarding welcome (light) | Pale grey descriptions on a light card, low contrast. | Darken secondary text one step. |
| Server list, Settings, Diagnostics, Transfers, Shared Servers | Look native and current on iOS 27. | No change. |

## Follow-up (19 Nov 2026): glass and tidy-ups done

Approved as reversible UI details. Each is its own commit, so any one can be reverted alone (`git revert <hash>`):

| Commit | Change |
|---|---|
| `4de9e4e` | Terminal Actions, Command Palette and transcript search use the native iOS 27 glass style. |
| `de0959b` | Empty Workspace uses the system background with a centred hint and Add Session / Add Server buttons. |
| `930fe37` | Onboarding feature descriptions darker in light mode. |

Before: `~/dev/machine/records/termex/ios27-screens/{light,dark}/`. After: `~/dev/machine/records/termex/ios27-screens/after/{light,dark}/`. Text stays readable over glass in both modes. Still open: a long port-forward entry truncates in Command Palette (cosmetic).
