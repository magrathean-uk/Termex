# Copilot Instructions for Termex

Termex is an iOS SSH client built with **SwiftUI** and **SwiftData**. iOS 17.0+ deployment target, requires Xcode 17+.

## Build and Run Commands

### Schemes

- `Termex (Dev)` – Debug build for simulator/device
- `Termex (Release)` – Release build
- `SSHCore`, `ConfigKit`, `TerminalKit`, `AgentKit` – Individual package schemes

### Build for Simulator

```bash
xcodebuild -project Termex.xcodeproj \
  -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,name=MAIN' \
  -derivedDataPath /tmp/TermexDD \
  build
```

Find simulator names with `xcrun simctl list devices`.

### Run Tests

```bash
# Single package
xcodebuild -project Termex.xcodeproj -scheme SSHCore test

# All packages
xcodebuild -project Termex.xcodeproj -scheme SSHCore test && \
xcodebuild -project Termex.xcodeproj -scheme ConfigKit test && \
xcodebuild -project Termex.xcodeproj -scheme TerminalKit test && \
xcodebuild -project Termex.xcodeproj -scheme AgentKit test
```

Tests live in `Packages/*/Tests/` directories. Test scheme names match package names.

### Build a Single Package

```bash
cd Packages/SSHCore && swift build
```

## High-Level Architecture

### Navigation Flow

`TermexApp` → `ContentGate` → `OnboardingView` | `PaywallView` | `RootView`

- **`TermexApp`** initializes SwiftData (with CloudKit), registers RSA crypto, configures `SSHClient.shared` with `KnownHostsValidator`
- **`ContentGate`** gates on onboarding completion and subscription status
- **`RootView`** is the main navigation shell (servers, workspaces, tools, settings)

### Terminal Session Flow

`TerminalScreen` + `TerminalSessionViewModel`:
1. Resolves SSH config + auth material + proxy hops
2. Opens SSH shell via `SSHClient`
3. Applies configured port forwards
4. Streams I/O through SwiftTerm emulator

### Data Layers

| Layer | What | Where |
|-------|------|-------|
| SwiftData | `ServerProfile`, `KeyRecord`, `CertificateRecord`, `KnownHostRecord`, `Workplace`, `Snippet` | CloudKit-backed |
| Keychain | Passwords, private keys, passphrases | `LocalSecureStore` |
| UserDefaults | Runtime flags (demo mode, onboarding state) | Direct access |

### SSH Architecture (SSHCore)

`SSHClient` is an **actor** (always `await`) that manages:
- Connection lifecycle and caching (keyed by `ConnectionKey`)
- Auth modes: `password`, `keys`, `keysThenPassword`, `none`
- Proxy-hop chains (`SSHProxyHop` / ProxyJump)
- Port forwarding: local, remote, dynamic (SOCKS)
- Host-key validation via `KnownHostsValidator` → `KnownHostsStore` → `KnownHostsPromptCoordinator` (UI trust prompt)
- Network enable/disable policy (for demo mode)

### Demo Mode

Runtime policy switch (not a separate build). `SSHClient.shared.setNetworkConnectionsAllowed(false)` disables all live SSH; terminal output is simulated. Normal onboarding and navigation flows still execute.

## Key Conventions

### Secure Storage

All sensitive data (passwords, keys, passphrases) go through `LocalSecureStore` (Keychain). Never store secrets in SwiftData directly.

### SwiftData Relationships

Complex types stored as encoded JSON `Data` blobs due to SwiftData limitations:

```swift
@Model final class ServerProfile {
    var forwardConfigJSON: Data?  // Encoded [PortForward]
    var portForwards: [PortForward] { /* decode */ }
}
```

### Logging

Use the centralized `Log` enum with `os.Logger`:

```swift
Log.ssh.info("Connected to \(host)")
Log.keyImport.error("Failed to parse key")
```

Categories: `keyImport`, `certImport`, `ssh`, `picker`, `general`.

### Coding Style

- Prefer `guard let` for optional unwrapping
- Keep SwiftUI view bodies short; extract complex sections into subviews
- Use `@ViewBuilder` for conditional view hierarchies
- `SSHClient.shared` is an actor — always use `await`

## External Dependencies

- **SwiftTerm** (via TerminalKit) – Terminal emulation
- **SshConfig** – SSH config file parsing
- **swift-nio-ssh** (local fork in `Packages/`) – SSH protocol
- **swift-crypto** – Cryptographic operations
- **CBcrypt** (C target in SSHCore) – Password hashing
