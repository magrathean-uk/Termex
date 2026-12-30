# Architecture

## Repository map

- `Termex/App/` - app entry, gating, scene wiring
- `Termex/Core/` - SSH, security, storage, sync, diagnostics, transfer
- `Termex/Features/` - onboarding, terminal, servers, settings, keys, known hosts, snippets
- `Termex/UI/` - shared design system and common UI
- `TermexWidgets/` - Live Activity and widget extension
- `Packages/SSHCore/`, `Packages/SSHHybridKEX/`, `Packages/TerminalKit/`, `Packages/ConfigKit/`, `Packages/AgentKit/` - local packages
- `Packages/SwiftTerm/`, `Packages/swift-nio-ssh/`, `Packages/magrathean-stats/` - vendored packages
- `fuzz/` - parser fuzzing on Linux
- `TermexTests/` - unit and integration coverage
- `TermexUITests/` - UI and marketing screenshot flows
- `scripts/` - live SSH, release, and gate helpers

## Runtime shape

1. `TermexApp` initializes SwiftData, secure storage, sync mode, crypto, and the shared SSH client.
2. `ContentGate` chooses onboarding, demo mode, or the main shell.
3. `RootView` restores the last route when possible.
4. `TerminalScreen` and `TerminalSessionViewModel` resolve auth, tmux attach, and forwards before opening the shell.
5. `KnownHostsPromptCoordinator` serializes host-key trust prompts while `KnownHostsStore` enforces trust at the SSH layer.
6. `DiagnosticsArchiveBuilder` and `TermexArchiveTransfer` package support and migration data.

## Held text in Force Line Mode

Force Line Mode holds typed and pasted text until Return. The key tray always says that it holds text, but shows the
text only after a tap on Show Text, because it can be a password. That request counts for one held line
(`HeldTextReveal` in `ExtraKeysView.swift`).

| What happens | The held text on screen |
| --- | --- |
| Text is typed or pasted | Hidden, with a Show Text button. A line that is already shown stays shown. |
| Show Text is held down | No change until the finger lifts. |
| The finger lifts on the button | Shown, or hidden again with Hide Text. |
| The finger leaves the button before it lifts | No change. |
| The keyboard goes down or comes back | No change: shown text stays shown and hidden text stays hidden. |
| Return finds no connection, or a Tab or arrow key is dropped | No change, because the line is still held. |
| Return, Esc, a control key or Backspace empties the line | Gone, with its button. The next line starts hidden. |
| The app leaves the front, also for the app switcher or Control Centre | Hidden, and still hidden on return. The line itself is kept. |
| The user leaves the terminal or chooses another workspace pane | Hidden on return. The line itself is kept. |
| Force Line Mode goes off while text is held | "Send Held Text?" gives only the number of lines. Show Text opens "Held Text" with the text, which leaving the app closes again. Cancel keeps the line, and the question comes back with the terminal. |

`TerminalInputSessionTests` covers these rules for the key tray, and that the first question does not print the text.
`testHeldTerminalTextStaysPrivateUntilRevealed` covers the button, the keyboard, leaving the app and the next line in
Demo Mode.

## Local builds

The everyday commands are in [AGENTS.md](../AGENTS.md#build-and-test). The [runbook](development/runbook.md)
covers setup, live tests and releases. The Xcode project records the version and build number.

## Authorised use

Only connect to systems you own or are explicitly authorised to access. See the
[terms of use](https://magrathean.uk/solutions/termex/terms/) for the full conditions,
including port forwarding and proxying.
