# Termex

Termex is an iOS SSH client built around reliable terminal work on real servers. The core promise is tmux-backed continuity: connect, disconnect, relaunch, and reattach without losing the session.

Built by [Magrathean UK](https://magrathean.uk).

## Current Release

- App Store version: `5.0`
- Build: `20`
- App Store text source: [`marketing/app-store/v5.0/metadata/`](./marketing/app-store/v5.0/metadata/)
- The Xcode project remains the version/build source of truth; `scripts/release_to_asc.sh` resolves both values from Release build settings.

## Canonical docs

- [Agent guide](./AGENTS.md)
- [Runbook](./RUNBOOK.md)
- [File transfer guide](./docs/file-transfer.md)
- [Current App Store metadata](./marketing/app-store/v5.0/metadata/)

## Repo map

- `Termex/App/` - app entry, gating, scene wiring
- `Termex/Core/` - SSH, security, storage, sync, diagnostics, transfer
- `Termex/Features/` - onboarding, terminal, servers, settings, keys, known hosts, paywall, snippets
- `Termex/UI/` - shared design system and common UI
- `TermexWidgets/` - Live Activity and widget extension
- `Packages/SSHCore/`, `Packages/TerminalKit/`, `Packages/ConfigKit/`, `Packages/AgentKit/` - local packages
- `TermexTests/` - unit and integration coverage
- `TermexUITests/` - UI and marketing screenshot flows
- `scripts/` - live SSH, release, and gate helpers

## Development quick start

Local build and test commands use shared DerivedData and SwiftPM cache paths. Source the workstation-local environment file or override it with `TERMEX_BUILD_ENV`:

```bash
source "${TERMEX_BUILD_ENV:-./build-env.sh}"
```

The local file must define `XCODE_DERIVED_DATA_PATH` and `SWIFTPM_SHARED_CACHE` and stay excluded from Git. Keep credentials and signing material outside this repository.

Build, UI, and release scripts honor `TERMEX_BUILD_ENV` (and the legacy `TERMEX_BUILD_ENV_PATH` alias), otherwise prefer `./build-env.sh` and fall back to `../build-env.sh`. They fail with a setup error if the file or either required value is missing, and preserve its DerivedData path unless `TERMEX_XCODE_DERIVED_DATA_PATH` is explicitly set.

Build the local app scheme:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" build
```

Run app tests:

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" test
```

Run focused package tests:

```bash
cd Packages/SSHCore && swift test
cd Packages/TerminalKit && swift test
cd Packages/ConfigKit && swift test
cd Packages/AgentKit && swift test
```

Run the full feature gate when SSH, terminal, SFTP, tmux, port forwarding, or release-risk code changes:

```bash
./scripts/run_full_feature_gate.sh
```

No repo-level lint, format, or standalone typecheck command is currently configured. Treat build and tests as the compile/typecheck gate unless a future task adds a real tool.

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
- Do not commit live fixture plists, credentials, derived data, generated archives, or generated screenshots.
- Treat vendored `Packages/SwiftTerm` and `Packages/swift-nio-ssh` as local source of truth, but update them only with intent.

## Legal

Copyright © 2026 Magrathean UK Ltd. All rights reserved.

Termex is proprietary software. See [`LICENSE`](./LICENSE) for the full licence text. Third-party components (notably swift-nio-ssh under Apache-2.0 and SwiftTerm under MIT, both vendored under `Packages/`) and their licences are listed in [`license.md`](./license.md). Public availability of this repository does not grant any right to copy, modify, redistribute, or use the Termex source outside the licence terms.

The published Termex application (iOS) is governed by the user-facing terms published at:

- Privacy Policy — <https://termexapp.eu/privacy/>
- Terms of Service — <https://termexapp.eu/terms/>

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
