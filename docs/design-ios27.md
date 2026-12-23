# iOS 27 design pass (design-ios27 branch, December 2026)

UI-only move to the system's own iOS 27 components and Liquid Glass, following the Human Interface Guidelines
(Materials, Buttons, Toolbars, Sheets) and the Xcode 27.3 SDK. No feature, data or session-handling change.
Ships as 2027.1.0 (build 32).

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
| Onboarding steps | Scroll view of hand-made cards: labelled fields on filled rounded backgrounds, custom chevron disclosure cards, radio-card pickers, metric pills, hand-drawn step capsules | Grouped `Form` per step: `LabeledContent` text fields, `DisclosureGroup` sections, inline `Picker` for the jump-host mode, `Toggle` rows for key and certificate selection, `LabeledContent` review rows, `ProgressView` for the step; the form runs under the status bar and footer with the system scroll edge effect |
| Colour scheme picker | Cards with strokes and a selection outline | Inset grouped list with one row per theme and a checkmark |
| Workspace | Demo banner slab, dashed "Add Session" tile | Navigation subtitle (session count, or the demo notice), system bordered button for the empty pane slot |
| Transfers list | Tinted status chips and pill action buttons | Coloured status text and small `.bordered` Resume/Retry buttons |
| Transcript search results | Capsule "Visible"/"Current" badges | SF Symbols (eye, checkmark) at the trailing edge |
| Terminal status capsules | Theme-coloured capsules | Thin material capsules (HIG: materials, not glass, over content) |
| Status dot, icons | Custom pulse animation, fixed icon point sizes | `circle.fill` with the system pulse symbol effect; icons use Dynamic Type text styles |
| App lock settings, renderer, workplace and file rows | Icon on a rounded tile, plain-style buttons | `Label` row, standard list buttons with a checkmark |
| Transfer progress under the terminal | Tap gesture on a progress bar | System borderless button around the progress bar |

SwiftTerm rendering is unchanged.

## Custom looks that stay, and why

- Terminal surface, its colour themes and the terminal samples in Settings and the colour picker: this is terminal
  rendering, which has no system equivalent.
- Extra keys bar: a keyboard accessory row of terminal keys (Esc, Ctrl, arrows) with tap and double-tap lock
  gestures; it sits in system glass, but the keys themselves have no system control. The hide-keyboard button is a
  system glass button.
- Terminal pane header in the workspace: a compact title strip over each terminal pane, drawn in the terminal theme,
  with a system borderless close button.
- Host key prompt: a floating glass panel over whatever screen asked for trust, since it can appear above a sheet where
  a second system sheet cannot be presented.
- Root server rows use two borderless buttons (open and edit), because a list row with two default buttons would fire
  both.
- Welcome-step app icon keeps its rounded clip: it is the app icon, not chrome.
- `StatusBadge` tags (key state, session badge): several short coloured tags can sit in one row; iOS has no tag
  control, and `.badge()` allows one per row.
- Host key fingerprint box keeps a system `.fill.quaternary` background so the monospaced fingerprint reads as one value.

## Screen titles

A list that fills the screen uses `screenTitleStyle()` from `Termex/UI/DesignSystem/ScreenTitle.swift`: a large title in one row with the toolbar buttons, without an empty row above it. A pushed screen inherits the style of the screen before it. A sheet with Cancel and Save, a detail screen inside Settings and the terminal use the inline title.

## Known trade-off

With the system navigation bar on the terminal screen the status bar is visible (UIKit lets a pushed view hide it only
while the navigation bar is hidden). On iPhone the terminal shows about two fewer rows than before.

## Screenshots

Before and after, iPhone 17 Pro Max and iPad Pro 13-inch (M5), iOS 27.2 simulator, from
`MarketingScreenshotTests`: `~/dev/work/design-ios27/termex/{before,after}/{iPhone17ProMax,iPad13}/`.

App Store set for 2027.1.0 (framed, demo data only): `marketing/app-store/screenshots/`.
