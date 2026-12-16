# iOS 27 design pass (design-ios27 branch, December 2026)

UI-only move to the system's own iOS 27 components and Liquid Glass, following the Human Interface Guidelines
(Materials, Buttons, Toolbars, Sheets) and the Xcode 27.3 SDK. No feature, data or session-handling change.
Planned to ship with every app as 2027.1.0; version numbers are untouched here.

## What changed

| Area | Before | After |
|---|---|---|
| Terminal screen | Hidden navigation bar, custom chrome row (close, title, three icon buttons) | System navigation bar: inline title and subtitle, Disconnect at leading, Forwards / Search / Actions as one trailing glass group. The terminal background runs under the bar. Session close still goes through the same `disconnectAndClose()` path. |
| Demo terminal, Workspace, Settings, Diagnostics, Shared Servers | Custom header rows with hand-drawn back buttons | System navigation bar, back button and toolbar items |
| Extra keys bar | Flat theme-coloured slab with outlined 4 pt keys | Floating glass capsule like the system keyboard bar, separate glass hide-keyboard button; active modifiers are an accent capsule. Tap, double-tap lock and haptics unchanged. |
| Transfer row under the terminal | Custom slab and icon buttons | System borderless buttons on the terminal background |
| Server list | Plain list, inline title, in-list search row | Inset grouped list, large title, system `.searchable`, Settings as a navigation link |
| Transfers | Full-screen cover with a custom header | Navigation stack with title and Done |
| Terminal Actions | Scroll view of glass rows (glass in the content layer) | Grouped list in a navigation stack with a system close button |
| Transcript search | Custom search field | System search field (`.searchable`, focused on open) |
| Host key prompt | Fake sheet with grabber, shadow and custom pill buttons | Floating glass panel with system glass buttons |
| Onboarding | Gradient background, custom glass slab footer, gradient primary button | Grouped background, `safeAreaBar` footer, `.glassProminent` / `.glass` buttons, field fills without outlines |
| Design system | Custom button styles, glass cards with strokes, unused icon button and gradients | `termexPrimaryAction()` / `termexSecondaryAction()` wrap system glass styles; content cards use the grouped background, not glass (HIG: no Liquid Glass in the content layer) |

SwiftTerm rendering is unchanged.

## Known trade-off

With the system navigation bar on the terminal screen the status bar is visible (UIKit lets a pushed view hide it only
while the navigation bar is hidden). On iPhone the terminal shows about two fewer rows than before.

## Screenshots

Before and after, iPhone 17 Pro Max and iPad Pro 13-inch (M5), iOS 27.2 simulator, from
`MarketingScreenshotTests`: `~/dev/work/design-ios27/termex/{before,after}/{iPhone17ProMax,iPad13}/`.
