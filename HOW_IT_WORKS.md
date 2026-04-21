# How it works

1. `TermexApp` initializes SwiftData, secure storage, crypto, sync mode, and the shared SSH client.
2. `ContentGate` decides whether the user lands in onboarding, paywall, or the main app shell.
3. `RootView` owns the server/workspace navigation model and restores resumable routes when possible.
4. `TerminalScreen` and `TerminalSessionViewModel` resolve auth, config, tmux attach behavior, and port forwards before opening the shell.
5. `KnownHostsPromptCoordinator` owns one app-root host-key trust queue, while `KnownHostsStore` enforces validation at the SSH layer.
6. `DiagnosticsArchiveBuilder` and `TermexArchiveTransfer` package support logs and encrypted transfer archives when users export data.

## Security rules

- Secrets stay in Keychain-backed storage and are never written into SwiftData records directly.
- Known-host validation is enforced before connection.
- iCloud sync applies only to syncable metadata; device-local secrets still need local secure storage.
- Demo mode disables live SSH networking at the transport layer while preserving the UI flow.
