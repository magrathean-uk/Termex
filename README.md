# Termex

Termex is an iOS SSH client built around reliable terminal work on real servers. The core promise is tmux-backed continuity: connect, disconnect, relaunch, and reattach without losing the session.

Built by [Magrathean UK](https://magrathean.uk).

## Current Release

- App Store: `3.0.0`
- Build: `11`
- Repository tag: `v3.0.0`
- Headline areas in this release: native SFTP file transfer, SHA-256 verification, resumable progress, OSC 7 remote folder detection, shell integration installer, iOS 26 Liquid Glass terminal chrome, tmux-safe resume, known-host enforcement, demo mode, diagnostics, and architecture hardening.
- App Store metadata for this release lives in [`docs/releases/v3.0.0-app-store.md`](./docs/releases/v3.0.0-app-store.md).

## Canonical docs

- [Agent guide](./AGENTS.md)
- [Runbook](./RUNBOOK.md)
- [File transfer guide](./docs/file-transfer.md)
- [Release metadata](./docs/releases/v3.0.0-app-store.md)

## Repo map

- `Termex/App/` - app entry, gating, scene wiring
- `Termex/Core/` - SSH, security, storage, sync, diagnostics, transfer
- `Termex/Features/` - onboarding, terminal, servers, settings, keys, known hosts, paywall, snippets
- `Termex/UI/` - shared design system and common UI
- `Packages/SSHCore/`, `Packages/TerminalKit/`, `Packages/ConfigKit/`, `Packages/AgentKit/` - local packages
- `TermexTests/` - unit and integration coverage
- `TermexUITests/` - UI and marketing screenshot flows
- `scripts/` - live SSH, release, and gate helpers

## Runtime shape

1. `TermexApp` initializes SwiftData, secure storage, sync mode, crypto, and the shared SSH client.
2. `ContentGate` chooses onboarding, paywall, or the main shell.
3. `RootView` restores the last route when possible.
4. `TerminalScreen` and `TerminalSessionViewModel` resolve auth, tmux attach, and forwards before opening the shell.
5. `KnownHostsPromptCoordinator` serializes host-key trust prompts while `KnownHostsStore` enforces trust at the SSH layer.
6. `DiagnosticsArchiveBuilder` and `TermexArchiveTransfer` package support and migration data.

## Notes

- Secrets stay in Keychain-backed storage. Syncable metadata is separate from device-local secrets.
- Known-host validation is required before connect.
- The checked-in StoreKit config lives at `Termex/Resources/Products.storekit`.
- Local development usually runs the `Termex (Dev)` scheme.

## Legal

Copyright © 2026 Magrathean UK Ltd. All rights reserved.

Termex is proprietary software. See [`LICENSE`](./LICENSE) for the full licence text. Third-party components (notably swift-nio-ssh under Apache-2.0 and SwiftTerm under MIT, both vendored under `Packages/`) and their licences are listed in [`LICENSE.md`](./LICENSE.md). Public availability of this repository does not grant any right to copy, modify, redistribute, or use the Termex source outside the licence terms.

The published Termex application (iOS) is governed by the user-facing terms published at:

- Privacy Policy — <https://magrathean.uk/apps/termex/privacy/>
- Terms of Service — <https://magrathean.uk/apps/termex/terms/>

### Authorised use only

Termex is an SSH client. **You may use Termex only to connect to systems you own, or to which you have explicit authorisation from the lawful owner**, and to traverse only networks you are authorised to use. Unauthorised access to a computer system is a criminal offence under the **Computer Misuse Act 1990** in the United Kingdom, the **Computer Fraud and Abuse Act** in the United States, and equivalent laws elsewhere. You bear sole responsibility for ensuring compliance with applicable law and with any contractual or organisational obligations.

Port forwarding, SOCKS5 proxying, and jump-host routing must not be used to bypass network access controls or content restrictions imposed by the operator of any network you do not own or are not authorised to traverse.

### Cryptography and export

Termex contains and links to cryptographic functionality (SSH, SFTP, the Apple platform crypto libraries) and may be subject to UK, US, EU, and other export-control and sanctions laws. By using Termex you confirm you are not in a comprehensively embargoed country and not on any UK, US, EU, or UN list of restricted parties.

### Trademarks and disclaimers

Linux is a registered trademark of Linus Torvalds. SSH and OpenSSH are projects of the OpenBSD project and others. tmux is a project by Nicholas Marriott and contributors. SwiftTerm is the work of Miguel de Icaza and the xterm.js authors. Apple, the Apple logo, iPhone, iPad, iOS, and Swift are trademarks of Apple Inc.

Termex is **not affiliated with, endorsed by, sponsored by, or in any way officially connected to** any of these projects, companies, or rights holders. References to these names exist solely for descriptive interoperability. All trademarks remain the property of their respective owners.

### Reporting

For security issues, see [`SECURITY.md`](./SECURITY.md). For licensing or commercial enquiries, email <contact@magrathean.uk>.

---

Magrathean UK Ltd. is a company registered in England and Wales (Company No. 16955343) with registered office at 16 Caledonian Court West Street, Watford, England, WD17 1RY.
