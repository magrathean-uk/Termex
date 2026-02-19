# Termex

Termex is an iOS SSH client built with SwiftUI and SwiftData.

It provides:
- Guided onboarding for first-server setup
- SSH auth with password, keys, and key+password fallback
- SSH certificates and key/cert attachment
- Known-host trust and mismatch protection
- Port forwarding (local, remote, dynamic)
- Multi-terminal workspace views
- Snippets, SSH config host import, and settings
- Demo mode that keeps the full app flow while disabling live SSH

## Project Status

This repository is prepared for **v0.9**.

## Requirements

- macOS with Xcode 17+
- iOS Simulator / iOS device target (deployment target: iOS 17.0)

## Tech Stack

- SwiftUI for UI
- SwiftData for local app models
- StoreKit 2 for subscription/paywall flow
- `SSHCore` local package for SSH sessions and forwarding
- `TerminalKit` + SwiftTerm for terminal emulation
- `ConfigKit` for parsing `ssh_config`
- iCloud CloudKit-backed SwiftData container configuration

## Repository Layout

- `Termex/` app source
- `Termex/App/` app bootstrap and access gating
- `Termex/Core/` models, SSH helpers, secure storage, config storage
- `Termex/Features/` feature screens and workflows
- `Packages/` local Swift packages (`SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`)

## Build and Run (Simulator)

```bash
xcodebuild -project Termex.xcodeproj \
  -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,name=MAIN' \
  -derivedDataPath /tmp/TermexDD \
  build

xcrun simctl install booted /tmp/TermexDD/Build/Products/Debug-iphonesimulator/Termex.app
xcrun simctl launch booted com.magrathean.TermexApp
```

If your simulator is not named `MAIN`, use `xcrun simctl list devices` to find its identifier.

## Core Runtime Flow

1. `TermexApp` initializes SwiftData and SSH host-key validation.
2. `ContentGate` decides onboarding/paywall/root flow.
3. Onboarding creates the first server profile and can auto-open terminal.
4. `RootView` is the main navigation shell for servers/workspaces/tools/settings.
5. `TerminalScreen` resolves auth + config + forwards and opens SSH shell.
6. `KnownHostsPromptCoordinator` handles host trust prompts in UI.

## Security Notes

- Sensitive values (passwords, private keys, passphrases) are stored in Keychain via `LocalSecureStore`.
- Host key validation is enforced through the known-hosts store.
- Demo mode sets `SSHClient` network policy to disabled (`setNetworkConnectionsAllowed(false)`) so no live SSH connections are made.

## Additional Documentation

- `FEATURES.md` for a detailed feature matrix
- `HOW_IT_WORKS.md` for architecture and data flow details
