# Repository Guidelines

## Project Structure & Module Organization
`Termex/` contains the iOS app. Use `Termex/App/` for app startup and flow gating, `Termex/Core/` for models, SSH, and storage, and `Termex/Features/` for user-facing flows such as onboarding, servers, settings, and terminal workspaces. Shared assets live in `Termex/Resources/Assets.xcassets`; reusable UI and helpers live in `Termex/Shared/`. Local Swift packages live in `Packages/`: `SSHCore`, `TerminalKit`, `ConfigKit`, and `AgentKit`. Package tests currently live under `Packages/SSHCore/Tests/`.

## Build, Test, and Development Commands
Build the app for simulator with:
```bash
xcodebuild -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=MAIN' build
```
Use `Termex (Release)` to verify production settings. Run package tests with:
```bash
xcodebuild -project Termex.xcodeproj -scheme SSHCore test
```
For simulator install/launch, follow the sequence in `README.md` with `xcrun simctl install booted ...` and `xcrun simctl launch booted com.magrathean.TermexApp`.

## Coding Style & Naming Conventions
Use Swift with standard Xcode formatting: 4-space indentation, one primary type per file, and clear access control. Prefer `UpperCamelCase` for types, `lowerCamelCase` for properties/functions, and organize files by feature, for example `Termex/Features/Terminal/TerminalScreen.swift`. Keep SwiftUI views small and push SSH, storage, and parsing logic into `Core/` or package modules. There is no repo-wide formatter configured for the app yet; only vendored `Packages/swift-nio-ssh/` includes a `.swiftformat`, so do not assume automatic formatting.

## Testing Guidelines
Add XCTest coverage alongside the module you change. Follow existing naming like `OpenSSHKeyParserTests.swift` and test methods such as `testEncryptedKeyRequiresPassphrase()`. Prefer package-level unit tests for parsing, protocol, and SSH logic; document manual simulator checks for SwiftUI flows when automated coverage is missing.

## Commit & Pull Request Guidelines
Recent history favors short, imperative subjects, often with prefixes like `chore:`; use descriptive messages such as `fix: handle known-host mismatch on reconnect`. Keep commits focused. PRs should summarize user-visible impact, list tested commands, link the relevant issue, and include simulator screenshots for UI changes.

## Security & Configuration Tips
Never commit secrets, private keys, or real host data. Sensitive values belong in Keychain-backed storage, and SSH trust changes should preserve known-host validation behavior.
