# How Termex Works

## 1. Startup and Initialization

### `TermexApp`

On app launch:
- SwiftData schema is created with app models.
- `ModelContainer` is initialized.
- `RSAKeySupport.registerAlgorithms()` is called for crypto support.
- `SSHClient.shared` is configured with:
  - `KnownHostsValidator` for host-key validation
  - network policy (`allowed` vs `disabled`) based on demo mode flag

If initialization fails, the app shows a fatal startup error screen.

## 2. Access Gating and Entry Flow

### `ContentGate`

`ContentGate` controls the top-level user flow:
- Not onboarded: show `OnboardingView`
- Onboarded + has access: show `RootView`
- Onboarded + no access: show `PaywallView`

It also:
- Persists onboarding completion
- Handles demo-mode enablement
- Seeds demo data if needed
- Creates the onboarding server profile and can pass its ID to `RootView` for auto-opening terminal

## 3. Onboarding Pipeline

### `OnboardingView`

Onboarding captures:
- Base connection (name, host, port, username)
- Auth mode and password
- Key/certificate identity selections
- Jump-host mode:
  - direct
  - existing server
  - new custom jump host
- Port forwards

Submission behavior:
- In live mode: performs a real SSH connection verification before completing
- In demo mode: bypasses network verification and completes with mocked status

## 4. Data Model and Persistence

### SwiftData entities

- `ServerProfile`: server + auth preferences + forwards + jump host pointer
- `KeyRecord`: key metadata + secure store IDs + cert attachments
- `CertificateRecord`: certificate metadata and parsed details
- `KnownHostRecord`: trusted host fingerprints
- `Workplace`: named server grouping
- `Snippet`: reusable command snippets

Most relationship-like arrays are stored as encoded `Data` blobs in model properties (JSON encoded/decoded helpers).

## 5. Secure Storage

### `LocalSecureStore`

Sensitive materials are stored in Keychain (`kSecClassGenericPassword`), including:
- server passwords
- private key blobs
- saved key passphrases

`LocalSecureStore` also includes legacy file-store migration into Keychain.

## 6. SSH Architecture

### `SSHCore`

`SSHClient` is an actor that manages:
- connection lifecycle
- reusable connection cache keyed by route (`ConnectionKey`)
- shell sessions
- forwarding sessions
- host-key validator integration
- app-wide network enable/disable policy

Core capabilities:
- Direct SSH connections
- Proxy-hop chains
- Auth modes (`password`, `keys`, `keysThenPassword`, `none`)
- Keep-alive scheduling
- Local/remote/dynamic forwarding

## 7. Host-Key Trust Flow

1. SSH handshake delivers server public key.
2. `KnownHostsValidator` delegates to `KnownHostsStore`.
3. Store checks for existing `KnownHostRecord` for host:port.
4. If missing, `KnownHostsPromptCoordinator` requests a UI trust decision.
5. User decision is persisted (or connection denied).

Mismatch behavior:
- If host fingerprint changed, connection fails with explicit mismatch error.

## 8. Terminal Session Flow

### `TerminalScreen` + `TerminalSessionViewModel`

When a terminal screen appears:
- Resolve config (from saved profile + optional ssh_config host)
- Resolve authentication material (password, keys, certs)
- Resolve proxy hops
- Build optional agent identity provider
- Open SSH shell and stream output into terminal controller
- Apply configured forwards

User input path:
- Terminal emulator bytes -> `viewModel.send(...)` -> SSH shell

Session teardown:
- Stop forwards
- Close shell
- release/disconnect SSH connection lease

### Demo mode behavior

In demo mode terminal:
- no network calls are made
- output is simulated
- commands are mocked
- forward creation returns demo-friendly error

## 9. Feature Modules

### Servers

`RootView`, `EditServerView`, `EditWorkplaceView`:
- list/edit/delete servers
- workplace grouping
- navigate to terminal or tools

### Keys and Certificates

`KeysView`, `CertificatesView`:
- import, parse, list, delete
- certificate attachments to keys

### SSH Config

`SSHConfigHostsView`:
- import/config bookmark
- resolve aliases
- inspect resolved host values

### Snippets

`SnippetsView`:
- store commands
- inject commands in terminal context

### Settings

`SettingsView`:
- terminal appearance and keep-alive
- legal/support links
- wipe-all-app-data operation

## 10. Wipe/Reset Behavior

The settings “Wipe All App Data” action clears:
- all SwiftData entities
- all secure store items
- config bookmark
- onboarding state
- demo mode state
- runtime defaults in `UserDefaults`

This is intended to return the app to near-first-launch behavior.

## 11. Demo Mode Model

Demo mode is designed as a runtime policy switch, not a separate app:
- user still uses onboarding and normal navigation
- server CRUD still works
- terminal UI remains the same
- only live SSH networking is disabled

This allows full product walkthroughs without touching real infrastructure.
