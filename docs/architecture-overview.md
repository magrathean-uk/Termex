# Termex Architecture Overview

## App Structure (Current Target)

- App entry: `Termex/TermexApp.swift`
- Root navigation: `Termex/RootView.swift`
- Terminal session UI + view model: `Termex/TerminalScreen.swift`
- Multi-terminal workspace: `Termex/TerminalWorkspaceView.swift`
- Terminal pane component: `Termex/TerminalPaneView.swift`
- Terminal UI wrapper (SwiftTerm): `Packages/TerminalKit/Sources/TerminalKit/TerminalView.swift`
- SSH core (connections, shell, forwards): `Packages/SSHCore/Sources/SSHCore/`
- SSH config parsing: `Packages/ConfigKit/Sources/ConfigKit/`
- Agent forwarding: `Packages/AgentKit/Sources/AgentKit/`
- Key management: `Termex/KeysView.swift`, `Termex/KeychainHelper.swift`
- Certificate management: `Termex/CertificatesView.swift`
- Known hosts trust flow: `Termex/KnownHostsStore.swift`, `Termex/KnownHostsView.swift`

Legacy prototypes live at `LegacyTermex/` and root-level `ContentView.swift`/`TerminalView.swift`; they are not part of the build.

## SSH Flow and Tunneling

- `SSHClient` manages pooled connections keyed by host/port/user.
- `openShell` opens a child session channel and returns `SSHShellSession` streaming output.
- `ProxyJump` is supported by chaining `direct-tcpip` channels across hops.
- Forwards:
  - Local forwarding runs a local TCP server that proxies to `direct-tcpip`.
  - Dynamic forwarding runs a SOCKS5 server and proxies to `direct-tcpip`.
  - Remote forwarding uses global `tcpip-forward` requests and handles inbound `forwarded-tcpip` channels.
- Agent forwarding is implemented by serving the OpenSSH agent protocol over an SSH channel when requested.

## Known Hosts and Host Key Verification

- Host keys are verified against a local SwiftData store.
- Unknown keys prompt the user to trust or deny.
- Mismatches fail with a clear error.

## Multi-Terminal Layout

- Phone: 2 panes (portrait = vertical split, landscape = horizontal split).
- iPad: 4 panes (2x2 grid).
- Empty slots render an "Add Session" tile to maintain layout balance.

## iOS Design Principles Applied

- Use standard navigation (`NavigationStack`, `List`, `Form`) for clarity and predictability.
- Respect safe areas; keep controls in the navigation bar where possible.
- Provide explicit error/confirmation alerts.
- Keep touch targets large and avoid overcrowding in grid headers.

