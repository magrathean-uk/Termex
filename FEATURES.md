# Termex Feature List

## 1. Onboarding and First-Run Experience

- Guided multi-step onboarding:
  - Welcome
  - Connection details
  - Authentication mode
  - Key/certificate selection
  - Jump-host setup
  - Port forwarding
  - Review + connection test
- Inline key and certificate import during onboarding
- Existing jump-host selection or custom jump-host creation in onboarding
- Friendly validation and error messages for missing/invalid input
- Optional “Add Later” path that skips immediate server creation
- Optional Demo Mode activation from onboarding welcome screen
- Auto-open terminal after successful onboarding server creation

## 2. SSH Connection Features

- SSH shell sessions via `SSHCore`
- Authentication modes:
  - Password
  - Key
  - Keys then password fallback (auto)
- Multiple key identities support
- SSH certificate-aware key material support
- Proxy jump chain support (`SSHProxyHop`)
- Connection keep-alive support
- Host-key validation before trust

## 3. Known Hosts Security

- Stores trusted hosts in `KnownHostRecord`
- First-connect trust prompt with host, port, key type, and fingerprint
- Blocks connection if user denies trust
- Detects host key mismatch and raises explicit security error
- Known hosts list UI with delete/edit mode

## 4. Key Management

- Import OpenSSH private keys via paste or file picker
- Detect encrypted keys
- Optional passphrase save to secure storage
- Key parsing/validation before save
- Fingerprint display
- Key status badges (encrypted/unlocked/cert-attached/passphrase saved)
- Delete keys with secure store cleanup

## 5. Certificate Management

- Import OpenSSH certificate text/file
- Certificate metadata extraction when parseable:
  - Type
  - Fingerprint
  - Principals
  - Validity window
  - Signer information (if present)
- Auto-attach certificate to matching key fingerprint when possible
- Certificate deletion with key-attachment cleanup

## 6. Server Profiles

- CRUD server profiles
- Editable fields:
  - Name, host, port, username
  - Auth mode and credentials
  - Preferred key IDs
  - Preferred certificate IDs
  - IdentitiesOnly
  - Port forwards
  - Jump host reference
- Server listing with swipe edit/delete actions

## 7. SSH Config Integration

- Import and bookmark `ssh_config` file/location
- Parse and display discovered host aliases
- View host-level details:
  - Host/user/port
  - ForwardAgent
  - IdentityFile values
  - IdentitiesOnly
  - ProxyJump
- Apply selected config host values into onboarding/server forms

## 8. Terminal Experience

- Full terminal UI using SwiftTerm through `TerminalKit`
- Input/output streaming from SSH shell
- Terminal status overlays (connecting/demo states)
- Connection error and passphrase alerts
- Extra keys bar:
  - Esc, Tab, Ctrl modifier, arrows, pipe
- Keyboard shortcuts for snippets and forwarding sheets

## 9. Port Forwarding

- Forward types:
  - Local
  - Remote
  - Dynamic (SOCKS-style)
- Auto-start configured forwards for a session
- Manual forward start/stop controls in `ForwardsView`
- Active forward list with source labels (config/manual)

## 10. Multi-Terminal Workspace

- Workspace view with split panes
- iPhone/iPad adaptive pane limits/layout
- Add/remove active terminal panes
- Workplace entities for grouping server IDs
- Create/edit/delete workplaces

## 11. Snippets

- Create reusable command snippets
- Snippet picker inside terminal
- Insert snippet command directly into active session
- Delete snippets from list

## 12. Subscription and Access Control

- StoreKit 2 yearly subscription flow
- Product loading, purchase, restore
- Entitlement/status caching
- Access gate behavior:
  - First launch onboarding
  - Paywall for no-access users
  - Root app for active users

## 13. Demo Mode

- Demo mode can be enabled from onboarding or paywall
- Demo mode uses normal app flow (onboarding, servers, tools, terminal UI)
- Live SSH networking disabled app-wide
- Terminal runs in simulated behavior instead of real server connection
- Demo seed data (server/workspace/snippet) for quick exploration

## 14. Settings and Reset

- Terminal appearance settings:
  - Font family
  - Font size
  - Color scheme
- Keep-alive settings
- Legal/support links
- “Reset to Defaults” for terminal settings
- “Wipe All App Data” danger action that clears:
  - SwiftData models
  - Secure store data
  - onboarding/access flags
  - demo mode flag
  - config bookmark

## 15. Data and Storage

- SwiftData models:
  - `ServerProfile`
  - `KeyRecord`
  - `CertificateRecord`
  - `KnownHostRecord`
  - `Workplace`
  - `Snippet`
- Keychain-backed `LocalSecureStore` for sensitive secrets
- Legacy secure-store migration behavior included
