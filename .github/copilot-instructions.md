# Copilot Instructions for Termex

Termex is an iOS SSH client built with **SwiftUI** and **SwiftData**. This file documents essential patterns and workflows for working in this codebase.

## Build and Run Commands

### Build for Simulator (Dev scheme)

```bash
xcodebuild -project Termex.xcodeproj \
  -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,name=MAIN' \
  -derivedDataPath /tmp/TermexDD \
  build

# Install and launch on simulator
xcrun simctl install booted /tmp/TermexDD/Build/Products/Debug-iphonesimulator/Termex.app
xcrun simctl launch booted com.magrathean.TermexApp
```

To find your simulator name: `xcrun simctl list devices`

### Build and Run (Release scheme)

```bash
xcodebuild -project Termex.xcodeproj \
  -scheme 'Termex (Release)' \
  -destination 'platform=iOS Simulator,name=MAIN' \
  build
```

### Run Tests

Individual package tests:

```bash
xcodebuild -project Termex.xcodeproj -scheme SSHCore test
xcodebuild -project Termex.xcodeproj -scheme ConfigKit test
xcodebuild -project Termex.xcodeproj -scheme TerminalKit test
xcodebuild -project Termex.xcodeproj -scheme AgentKit test
```

Full test suite:

```bash
xcodebuild -project Termex.xcodeproj test
```

### Build Packages

```bash
cd Packages/SSHCore && swift build
cd Packages/TerminalKit && swift build
cd Packages/ConfigKit && swift build
cd Packages/AgentKit && swift build
```

## High-Level Architecture

### App Structure

- **`Termex/App/`** – App bootstrap and SwiftData initialization
- **`Termex/Core/`** – Models, SSH helpers, secure storage, config storage
- **`Termex/Features/`** – Feature screens and workflows (servers, keys, terminal, settings, etc.)
- **`Packages/`** – Local Swift packages for reusable functionality

### Core Runtime Flow

1. **`TermexApp`** (entry point)
   - Initializes SwiftData with models: `ServerProfile`, `KeyRecord`, `CertificateRecord`, `KnownHostRecord`, `Workplace`, `Snippet`
   - Sets up `SSHClient.shared` with `KnownHostsValidator`
   - Registers RSA crypto algorithms
   - Handles demo-mode network policy

2. **`ContentGate`** (top-level navigation gate)
   - Routes to `OnboardingView` if not onboarded
   - Routes to `PaywallView` if no subscription access
   - Routes to `RootView` if fully onboarded with access

3. **`RootView`** (main navigation shell)
   - Manages navigation between servers, workspaces, tools, and settings
   - Can auto-open terminal after onboarding

4. **`TerminalScreen` + `TerminalSessionViewModel`**
   - Resolves SSH config + auth material + proxy hops
   - Opens SSH shell session via `SSHClient`
   - Applies configured port forwards
   - Streams terminal I/O through SwiftTerm emulator

### Data Persistence

- **SwiftData models** – All app entities stored with CloudKit sync capability
- **Keychain (LocalSecureStore)** – Passwords, private keys, passphrases
- **UserDefaults** – Runtime flags (demo mode, onboarding state, config bookmark)

### SSH Architecture (SSHCore)

`SSHClient` is an actor that manages:
- Connection lifecycle and caching (keyed by `ConnectionKey`)
- Authentication modes: `password`, `keys`, `keysThenPassword`, `none`
- Proxy-hop chains (ProxyJump)
- Port forwarding: local, remote, dynamic (SOCKS)
- Host-key validation with `KnownHostsValidator`
- Network enable/disable policy (for demo mode)

### Key Flows

**Host-Key Trust Flow:**
1. SSH handshake delivers server public key
2. `KnownHostsValidator` → `KnownHostsStore` lookup
3. If missing, `KnownHostsPromptCoordinator` requests UI decision
4. User decision persisted in `KnownHostRecord`
5. Mismatch detected → connection fails with explicit error

**Onboarding Workflow:**
- Captures: connection details, auth mode, keys/certs, jump-host, port forwards
- In live mode: performs real SSH connection verification before completion
- In demo mode: bypasses network verification
- Creates initial `ServerProfile` and can auto-open terminal

**Demo Mode:**
- Runtime policy switch (not a separate build)
- Uses normal onboarding and navigation flows
- `SSHClient.shared.setNetworkConnectionsAllowed(false)` disables all live SSH
- Terminal output is simulated instead

## Key Conventions

### SwiftUI and SwiftData Patterns

- SwiftData models are annotated with `@Model` macro
- Use `@Query` for reactive data binding in views
- Environment models passed via `.environment()` modifier
- Async operations wrapped in `.task {}` blocks

Example:
```swift
@Query var profiles: [ServerProfile]
var body: some View {
    List(profiles) { profile in
        // ...
    }
}
```

### Secure Storage

- All sensitive data (passwords, keys, passphrases) go through `LocalSecureStore`
- Never store secrets in SwiftData directly
- `LocalSecureStore` handles Keychain operations and legacy file-store migration

```swift
try await localSecureStore.store(password, for: key)
let password = try await localSecureStore.retrieve(for: key)
```

### SSH Client Usage

`SSHClient.shared` is an actor—always use `await`:

```swift
let shell = try await SSHClient.shared.openShell(
    route: connectionRoute,
    authMode: .keys(keyIdentities),
    config: sshConfig
)
try await shell.send("ls\n")
```

### Connection Routes and Proxy Hops

- Use `ConnectionRoute` to encapsulate host/port/proxy chain
- Build proxy hops with `SSHProxyHop` array
- `SSHClient` caches connections by route

### SwiftData Relationships

Relationships stored as encoded `Data` blobs (JSON) due to SwiftData limitations with complex types:

```swift
@Model
final class ServerProfile {
    var forwardConfigJSON: Data?  // Encoded [PortForward]
    
    var portForwards: [PortForward] {
        // decode and return
    }
}
```

### Coding Style

- Use full explicit typing where ambiguous
- Prefer `guard let` for optional unwrapping
- Keep SwiftUI view bodies under 50 lines; extract complex sections into subviews
- Use `@ViewBuilder` for conditional view hierarchies

### Error Handling

- SSH errors surface through `KnownHostsPromptCoordinator` for host trust decisions
- Connection errors shown as alert overlays in `TerminalScreen`
- Passphrase entry via alert when key is encrypted and not cached
- Demo mode returns predictable mock errors for testing UI flows

### Testing Structure

- Unit tests in `Packages/*/Tests/` directories
- Test scheme names match package names (e.g., `SSHCore` scheme includes `SSHCoreTests`)
- No UI tests currently in main app (SwiftUI limitations)

## Wipe/Reset Behavior

The settings "Wipe All App Data" action clears:
- All SwiftData entities
- All Keychain/secure store items
- Config bookmark
- Onboarding completion state
- Demo mode flag
- UserDefaults runtime values

This is the reset path to near-first-launch behavior.

## Demo Mode Seeding

Demo mode optionally seeds sample data:
- `ServerProfile` for demo server
- `Workplace` for grouping
- `Snippet` for command examples

This allows product walkthroughs without touching real infrastructure.

## External Dependencies

- **SwiftTerm** (via TerminalKit) – Terminal emulation
- **SshConfig** – SSH config file parsing
- **SwiftNIO** (swift-nio-ssh) – Low-level SSH protocol
- **bcrypt** – Password hashing (CBcrypt)

Packages are managed via local Swift Package Manager references in the Xcode project.

## MCP Server Configuration

### SwiftLens (Swift Code Analysis) ⭐ Recommended

SwiftLens is essential for working with Termex's Swift codebase. Use it for:
- Analyzing Swift file symbols, imports, and structure
- Finding symbol definitions and references across files
- Getting hover information and type details
- Validating Swift code for compilation errors
- Extracting declarations and building an understanding of complex architectures

**When to use:**
- Understanding relationships between SwiftUI views and ViewModels
- Tracing SSH connection flows through `SSHClient` actor calls
- Analyzing SwiftData model dependencies and relationships
- Validating changes before building

**Example:** Use SwiftLens to find all callers of `SSHClient.shared.openShell()` or trace how `KnownHostsValidator` integrates with the app.

### LSP (Language Server Protocol) MCP

Generic language server support for Swift code navigation and diagnostics. Use when SwiftLens doesn't have a specific capability you need.

### GitHub MCP Server

Use to:
- Query repository issues and pull requests
- Search code across the repository
- Retrieve commit history and diffs
- Manage workflow artifacts and logs

**Configuration:**
No setup required—connects using GitHub CLI credentials.

### Playwright MCP Server

Use to test terminal UI flows (if extended to web-based testing). Current iOS app uses simulator, but Playwright can help with:
- Automating integration tests in simulator via xcrun
- Screenshot capture and comparison
- Regression testing of terminal output

**When to use:**
- Adding end-to-end test scenarios for onboarding or terminal workflows
- Validating UI state changes across app navigation
