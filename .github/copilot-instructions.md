# Copilot Instructions for Termex

Termex is an iOS SSH client built with **SwiftUI** and **SwiftData**. Deployment target iOS 26.0, Swift 6.0 (strict concurrency), Xcode 17+.

## Build and Run Commands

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
# Single package test suite
xcodebuild -project Termex.xcodeproj -scheme SSHCore test

# Single test case (from package directory)
cd Packages/SSHCore && swift test --filter testEncryptedKeyRequiresPassphrase

# All packages
xcodebuild -project Termex.xcodeproj -scheme SSHCore test && \
xcodebuild -project Termex.xcodeproj -scheme ConfigKit test && \
xcodebuild -project Termex.xcodeproj -scheme TerminalKit test && \
xcodebuild -project Termex.xcodeproj -scheme AgentKit test
```

Tests live in `Packages/*/Tests/` directories. Currently only `SSHCore` has tests (`OpenSSHKeyParserTests`).

### Build a Single Package

```bash
cd Packages/SSHCore && swift build
```

## Guardrails

These constraints **must** be preserved in all changes:

1. **Keychain-only secret storage** — All passwords, private keys, and passphrases go through `LocalSecureStore` (Keychain). Never store secrets in SwiftData.
2. **Host-key validation is mandatory** — All SSH connections validate via `KnownHostsValidator` → `KnownHostsStore`. Fingerprint mismatches are fatal.
3. **Demo mode preserves full UX** — Demo mode is a runtime policy switch (`SSHClient.shared.setNetworkConnectionsAllowed(false)`), not a separate build. Terminal UI is identical; only live SSH is blocked.
4. **SSH/parsing/forwarding logic belongs in Core or Packages** — Views handle only I/O streaming and error display. Push protocol logic into `Termex/Core/SSH/` or `Packages/`.
5. **Never commit secrets, signing assets, or local machine state.**

## High-Level Architecture

### Navigation Flow

`TermexApp` → `ContentGate` → `OnboardingView` | `PaywallView` | `RootView`

- **`TermexApp`** initializes SwiftData (with CloudKit), registers RSA crypto, configures `SSHClient.shared` with `KnownHostsValidator`
- **`ContentGate`** gates on onboarding completion and subscription status
- **`RootView`** is the main navigation shell (servers, workspaces, tools, settings)

### Terminal Session Flow

`TerminalScreen` + `TerminalSessionViewModel` (both in the same file):
1. Resolves SSH config + auth material + proxy hops
2. Opens SSH shell via `SSHClient`
3. Applies configured port forwards
4. Streams I/O through SwiftTerm emulator

Connection starts on `onAppear`; errors surface via `@Published var connectionError`.

### Data Layers

| Layer | What | Where |
|-------|------|-------|
| SwiftData | `ServerProfile`, `KeyRecord`, `CertificateRecord`, `KnownHostRecord`, `Workplace`, `Snippet` | CloudKit-backed |
| Keychain | Passwords, private keys, passphrases | `LocalSecureStore` |
| UserDefaults | Runtime flags (demo mode, onboarding state) | Direct access |

### Package Dependency Graph

```
SSHCore  →  AgentKit, swift-nio-ssh (local fork), swift-crypto, CBcrypt (C target)
ConfigKit  →  SshConfig (external)
TerminalKit  →  SwiftTerm (external, pinned revision)
AgentKit  →  swift-nio, swift-crypto
```

### SSH Architecture (SSHCore)

`SSHClient` is an **actor** (always `await`) that manages:
- Connection lifecycle and caching (keyed by `ConnectionKey`)
- Auth modes: `password`, `keys`, `keysThenPassword`, `none`
- Proxy-hop chains (`SSHProxyHop` / ProxyJump)
- Port forwarding: local, remote, dynamic (SOCKS)
- Host-key validation via `KnownHostsValidator` → `KnownHostsStore` → `KnownHostsPromptCoordinator` (UI trust prompt)
- Network enable/disable policy (for demo mode)

## Key Conventions

### Concurrency (Swift 6 Strict Mode)

- **Actors:** `SSHClient`, `KnownHostsStore`, `TermexAgentProvider` — always use `await`
- **@MainActor classes:** `SessionStore`, `KnownHostsPromptCoordinator`, `KeyUnlockCache`
- **Sendable structs** for cross-actor data: `ServerSnapshot`, `KeyPrompt`, `AuthResolutionOutcome`
- `SSHClient.shared` is an actor singleton — every call requires `await`

### SwiftData Relationships

Complex types stored as encoded JSON `Data` blobs due to SwiftData limitations:

```swift
@Model final class ServerProfile {
    var forwardConfigJSON: Data?  // Encoded [PortForward]
    var portForwards: [PortForward] { /* decode */ }
}
```

### Error Handling

Domain errors use `LocalizedError` with `errorDescription` for user-facing messages:

```swift
enum KnownHostsError: LocalizedError { case keyMismatch(...), trustDenied(...) }
enum AuthResolutionError: LocalizedError { case missingPassword, missingKeys }
```

### Dependency Injection

- `SessionStore.shared` (MainActor, ObservableObject) — manages terminal view models
- SwiftData: `@Environment(\.modelContext)` injected into views
- `SubscriptionManager.shared` passed via `.environment()`
- Most features use `@Query` for direct SwiftData access (no separate view models)

### Logging

Use the centralized `Log` enum with `os.Logger` (`Termex/App/Log.swift`):

```swift
Log.ssh.info("Connected to \(host)")
Log.keyImport.error("Failed to parse key")
```

Categories: `keyImport`, `certImport`, `ssh`, `picker`, `general`.

### Coding Style

- Prefer `guard let` for optional unwrapping
- Keep SwiftUI view bodies short; extract complex sections into subviews
- Use `@ViewBuilder` for conditional view hierarchies
