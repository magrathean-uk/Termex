# AI.md

## Overview
Termex is an iOS SSH client built with **SwiftUI**, **SwiftData**, and local Swift packages. All packages use **swift-tools-version 6.0** with strict concurrency. Deployment target iOS 17.0, Swift 6.0, Xcode 17+.

## Layout
- `Termex/App`: startup, gating, app shell.
- `Termex/Core`: models, storage, SSH helpers, secure storage.
- `Termex/Features`: onboarding, terminal, settings, workspaces, snippets, known hosts.
- `Packages/`: `SSHCore`, `TerminalKit`, `ConfigKit`, `AgentKit`, vendored `swift-nio-ssh`.
- `HOW_IT_WORKS.md` and `README.md`: architecture and usage.

## Commands
```bash
# Build (simulator)
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath /tmp/TermexDD build

# Build (device — find ID with: xcrun devicectl list devices)
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' \
  -destination 'platform=iOS,id=DEVICE_UDID' \
  -derivedDataPath /tmp/TermexDD -allowProvisioningUpdates build

# Tests
cd Packages/SSHCore && swift test        # 3 tests
cd Packages/TerminalKit && swift test    # 26 tests
```

Find simulator names with `xcrun simctl list devices`.

## Guardrails
- Preserve Keychain-backed secret storage and host-key validation.
- Demo mode must keep the UX intact while blocking live SSH networking.
- Push SSH, parsing, and forwarding logic into `Core` or `Packages`, not view code.
- Never commit secrets, signing assets, or local machine state.
