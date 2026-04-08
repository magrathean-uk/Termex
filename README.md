# Termex

Termex 2 is an iOS SSH client built for reliable terminal work on real servers. The release focus is tmux-backed continuity: start a remote session, disconnect, reopen the app, and get back to the shell you left running.

## What's new in v2

- tmux-first continuity with persistent per-server sessions and deterministic reattach
- better cold-launch restore back into the active server or workspace
- SSH diagnostics, connection reports, transcripts, and shareable debug bundles
- encrypted Termex archive import/export for servers, keys, certificates, known hosts, and workplaces
- Bonjour Shared Servers discovery for nearby SSH hosts
- inline onboarding key and certificate import, plus a cleaner host-key trust flow
- keyboard and terminal polish: explicit URL handling, extra-key presets, black/white terminal themes, and better terminal controls
- Face ID / App Lock support and optional iCloud metadata sync

## Core capabilities

- direct SSH sessions and persistent tmux sessions
- password, key, certificate, and auto authentication modes
- jump hosts, `ssh_config` import, and identities-only auth
- local, remote, and dynamic port forwarding
- multi-terminal workspaces
- encrypted server transfer archives
- built-in known-host verification and mismatch protection
- diagnostics export and live connection reporting

## Canonical docs

- [Features](./FEATURES.md)
- [How it works](./HOW_IT_WORKS.md)
- [Release notes](./RELEASE_NOTES.md)
- [AI guide](./AI.md)

## Tech stack

- SwiftUI for UI
- SwiftData for app metadata and syncable models
- Keychain-backed secure storage for passwords, private keys, and passphrases
- StoreKit 2 for subscription gating
- SSHCore, TerminalKit, ConfigKit, AgentKit, and vendored `swift-nio-ssh` in local packages

## Credentials

- App Store Connect uploads use `~/dev/creds/AuthKey_96SRQR4URV.p8`.
- That ASC key is shared with Termex, Nodex, and Teslatlas.
- Any GitHub auth notes should point at `~/dev/creds/git.key`.
- Do not commit files from `~/dev/creds/`.

## Build and test

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
cd Packages/SSHCore && swift test
cd Packages/TerminalKit && swift test
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,id=SIMULATOR_ID' -only-testing:'TermexUITests/TermexUITests/testOnboardingCreatesServerAgainstLiveSSHWhenConfigured' test
```

## Release upload

Use the shared App Store Connect key locally. Do not copy it into the repo.

```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Release)' -destination 'generic/platform=iOS' -archivePath /tmp/Termex.xcarchive archive
xcodebuild -exportArchive -archivePath /tmp/Termex.xcarchive -exportPath /tmp/Termex-export -exportOptionsPlist /tmp/Termex-exportOptions.plist -authenticationKeyPath ~/dev/creds/AuthKey_96SRQR4URV.p8 -authenticationKeyID <local key id> -authenticationKeyIssuerID <local issuer id>
```
