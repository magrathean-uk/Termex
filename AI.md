# AI.md

## Overview
Termex is an iOS SSH client built with SwiftUI, SwiftData, and local Swift packages for SSH, config parsing, terminal emulation, and agent helpers.

## Layout
- `Termex/App`: startup, gating, app shell.
- `Termex/Core`: models, storage, SSH helpers, secure storage.
- `Termex/Features`: onboarding, terminal, settings, workspaces, snippets, known hosts.
- `Packages/`: `SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`.
- `HOW_IT_WORKS.md` and `README.md`: architecture and usage.

## Commands
```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=MAIN' build
xcodebuild -project Termex.xcodeproj -scheme SSHCore test
```
For simulator install/launch, follow the exact `xcrun simctl` sequence in `README.md`.

## Guardrails
- Preserve Keychain-backed secret storage and host-key validation.
- Demo mode must keep the UX intact while blocking live SSH networking.
- Push SSH, parsing, and forwarding logic into `Core` or `Packages`, not view code.
