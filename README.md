# Termex

**Termex** is an iOS SSH client built with **SwiftUI** and **SwiftData**.

[![Swift 6](https://img.shields.io/badge/Swift-6.0-orange.svg)](https://swift.org)
[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-blue.svg)](https://developer.apple.com/ios/)
[![License](https://img.shields.io/badge/license-Proprietary-lightgrey.svg)]()

It provides:
- Guided onboarding for first-server setup
- SSH auth with password, keys, and key+password fallback
- SSH certificates and key/cert attachment
- Known-host trust and mismatch protection
- Port forwarding (local, remote, dynamic SOCKS)
- Multi-terminal workspace views
- Snippets, SSH config host import, and settings
- Demo mode that keeps the full app flow while disabling live SSH

## Current Release

**v1.5.0** (build 3) — Swift 6 strict concurrency, hardened SSH stack, UIKit-minimized UI.

See [RELEASE_NOTES.md](RELEASE_NOTES.md) for full changelog.

## Requirements

- macOS with Xcode 17+
- iOS 17.0+ (device or Simulator)
- Swift 6.0

## Tech Stack

- **SwiftUI** for all UI (no UIKit except where platform APIs require it)
- **SwiftData** with CloudKit sync for local models
- **StoreKit 2** for subscription/paywall flow
- **SSHCore** — local package for SSH sessions, auth, and forwarding (Swift 6 strict concurrency)
- **TerminalKit** + SwiftTerm for terminal emulation
- **ConfigKit** — SSH config file parsing
- **AgentKit** — SSH agent forwarding protocol
- **swift-nio-ssh** — vendored NIO SSH transport

## Repository Layout

```
Termex/
├── App/            App bootstrap, access gating, logging
├── Core/           Models, SSH helpers, secure storage
├── Features/       Feature screens (terminal, keys, settings, etc.)
├── Shared/         Shared utilities and UI components
Packages/
├── SSHCore/        SSH client actor, shell sessions, port forwarding
├── TerminalKit/    Terminal emulator UIViewRepresentable
├── ConfigKit/      SSH config file parser
├── AgentKit/       SSH agent protocol handler
└── swift-nio-ssh/  Vendored NIO SSH transport (Apple fork)
```

## Build and Run

```bash
# Simulator
xcodebuild -project Termex.xcodeproj \
  -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath /tmp/TermexDD \
  build

# Device (replace device ID)
xcodebuild -project Termex.xcodeproj \
  -scheme 'Termex (Dev)' \
  -destination 'platform=iOS,id=YOUR_DEVICE_UDID' \
  -derivedDataPath /tmp/TermexDD \
  -allowProvisioningUpdates \
  build
```

Use `xcrun simctl list devices` or `xcrun devicectl list devices` to find identifiers.

## Run Tests

```bash
cd Packages/SSHCore && swift test      # 3 tests (key parsing)
cd Packages/TerminalKit && swift test  # 26 tests (terminal, search, UTF-8)
```

## Core Runtime Flow

1. **`TermexApp`** initializes SwiftData, registers RSA crypto, configures `SSHClient.shared` with `KnownHostsValidator`.
2. **`ContentGate`** decides onboarding → paywall → root flow.
3. **`RootView`** is the main navigation shell for servers/workspaces/tools/settings.
4. **`TerminalScreen`** resolves auth + config + forwards and opens SSH shell.
5. **`KnownHostsPromptCoordinator`** handles host trust prompts in UI.

## Security

- Sensitive values (passwords, private keys, passphrases) stored in Keychain via `LocalSecureStore`. Never in SwiftData.
- Host key validation enforced through known-hosts store. Fingerprint mismatches are fatal.
- Clipboard paste sanitized against terminal injection.
- Demo mode disables SSH networking at the transport layer (`SSHClient.setNetworkConnectionsAllowed(false)`).

## Documentation

| Document | Description |
|----------|-------------|
| [FEATURES.md](FEATURES.md) | Complete feature matrix |
| [HOW_IT_WORKS.md](HOW_IT_WORKS.md) | Architecture and data flow |
| [RELEASE_NOTES.md](RELEASE_NOTES.md) | Version history and changelog |
| [AI.md](AI.md) | AI agent build/test instructions |
