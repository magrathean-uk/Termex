---
version: alpha
name: Termex
description: Native terminal client with clean rounded shell UI, monospaced command surfaces, and themeable terminal palettes anchored by green shell identity.
colors:
  background: "#F5F7FA"
  background-alt: "#E8EDF2"
  surface: "#FFFFFF"
  surface-alt: "#EEF2F6"
  primary: "#00D084"
  secondary: "#0F172A"
  tertiary: "#A8EEF7"
  text: "#111827"
  text-muted: "#6B7280"
  success: "#00D084"
  warning: "#FF9500"
  danger: "#CD0000"
typography:
  display-lg:
    fontFamily: "SF Pro Rounded, SF Pro Display, system-ui, sans-serif"
    fontSize: "32px"
    fontWeight: 700
    lineHeight: "38px"
    letterSpacing: "-0.02em"
  headline-md:
    fontFamily: "SF Pro Rounded, SF Pro Display, system-ui, sans-serif"
    fontSize: "22px"
    fontWeight: 600
    lineHeight: "28px"
    letterSpacing: "0em"
  body-md:
    fontFamily: "SF Pro Text, system-ui, sans-serif"
    fontSize: "16px"
    fontWeight: 400
    lineHeight: "24px"
    letterSpacing: "0em"
  label-sm:
    fontFamily: "SF Pro Text, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 600
    lineHeight: "16px"
    letterSpacing: "0.04em"
  mono-sm:
    fontFamily: "SF Mono, ui-monospace, monospace"
    fontSize: "13px"
    fontWeight: 500
    lineHeight: "18px"
    letterSpacing: "0em"
rounded:
  sm: "12px"
  md: "14px"
  lg: "20px"
  xl: "24px"
  full: "999px"
spacing:
  xs: "8px"
  sm: "12px"
  md: "16px"
  lg: "20px"
  xl: "24px"
  xxl: "32px"
components:
  card:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.text}"
    typography: "{typography.body-md}"
    rounded: "{rounded.lg}"
    padding: "{spacing.md}"
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "#003823"
    typography: "{typography.body-md}"
    rounded: "{rounded.md}"
    padding: "{spacing.md}"
    height: "48px"
  button-secondary:
    backgroundColor: "{colors.surface-alt}"
    textColor: "{colors.text}"
    typography: "{typography.body-md}"
    rounded: "{rounded.md}"
    padding: "{spacing.md}"
    height: "48px"
  terminal-pane:
    backgroundColor: "{colors.secondary}"
    textColor: "#E5E5E5"
    typography: "{typography.mono-sm}"
    rounded: "{rounded.md}"
    padding: "{spacing.md}"
---

## Overview
Termex balances a friendly native shell with serious terminal work. The surrounding app UI stays clean and rounded, while command panes can switch into stronger themed terminal identities.

## Colors
The outer shell is light and neutral by default. Green is the signature accent for terminal identity and positive command flow. Terminal panes may shift into black, amber, ocean, nord, paper, sepia, and other focused palettes.

## Typography
Use rounded system hierarchy for onboarding, forms, and navigation. Terminal content, connection detail, and command output must use monospaced text.

## Layout
The app is card-based for setup and management flows, then denser and more immersive inside the terminal workspace. Keep editing, forwarding, and multi-pane controls close to the active session.

## Elevation & Depth
Depth comes from grouped system surfaces and subtle border separation. Terminal panes should feel like contained instruments inside the broader native shell.

## Shapes
The main app uses generous rounded rectangles. Terminal overlays, key bars, and session controls use slightly tighter corners. Capsules are useful for compact status or modifier markers.

## Components
Main pieces are setup cards, terminal panes, extra key bars, connection sheets, port-forward rows, and compact action buttons for session control.

## File transfer subsystem

- Wire protocol lives in `Packages/SSHCore/Sources/SSHCore/SFTP/`.
- Engine lives in `Termex/Core/Transfer/SFTP/` and is per-server.
- Presentation lives in `Termex/Features/Transfers/`.
- `TerminalSessionViewModel` exposes `remoteCWD` and forwards button taps but contains no transfer logic.

## Do's and Don'ts
- Do keep command content monospaced and visually separate from app chrome.
- Do allow terminal themes to feel distinct while the outer shell stays coherent.
- Don't decorate the management flows like a gamer terminal skin.
- Don't flatten terminal controls into unlabeled icon soup.
