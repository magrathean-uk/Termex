# Release Notes

## 1.5.0 (Build 3)

### Swift 6 Strict Concurrency
- **All local packages upgraded to swift-tools-version 6.0** with strict concurrency checking enabled.
- **SSHCore**: Full Sendable audit — NIO channel handlers, auth delegates, and SSH connection types annotated with `@unchecked Sendable` (justified by NIO EventLoop guarantees). Eliminated force unwraps in shell-opening code path.
- **AgentKit**: Refactored NIO channel handler to use static async helper methods, resolving Swift 6 region-based isolation checker issues.
- **ConfigKit**: Added `Sendable` conformance to `SSHForwardSpec` and nested types.
- **TerminalKit**: Clean Swift 6 build with no changes required.

### Terminal Robustness
- **Fixed duplicate keyboard toolbar**: SwiftTerm's built-in input accessory view was duplicating Termex's custom ExtraKeysView. Now only the Termex toolbar appears.
- **Fixed terminal display corruption**: Terminal opens with correct device dimensions instead of hardcoded 80×24, eliminating TUI reflow glitches.
- **UTF-8 stream safety**: Stateful decoder buffers incomplete multi-byte characters at SSH chunk boundaries.
- **Updated SwiftTerm** to latest release with improved escape sequence handling and wide character rendering.
- **Font fallback chain**: Menlo → SF Mono → system monospace instead of silent fallback to proportional font.
- **Pixel-accurate resize**: Resize events include pixel dimensions for sixel graphics support.
- **Increased transcript buffer** from 512 KB to 2 MB.

### Security
- **Clipboard paste sanitization**: Pasted content stripped of ANSI escape sequences to prevent terminal injection.
- **Keychain error surfacing**: Specific errors logged and displayed instead of silent auth failure.
- **Session limit**: Max 10 concurrent sessions with memory pressure eviction.

### Performance
- **Shared JSON coders**: Eliminated repeated `JSONEncoder`/`JSONDecoder` allocation in SwiftData model computed properties.
- **Deprecated API cleanup**: Replaced `NSLock.lock()/unlock()` with `withLock {}`, `assign(from:)` with `update(from:)`, deprecated NIO pipeline methods with `syncOperations` equivalents.

### UIKit Minimization
- Replaced `Color(uiColor: .systemBackground)` with `Color(.systemBackground)` across onboarding and paywall views.
- Removed unnecessary `import UIKit` from PaywallView.
- Remaining UIKit usage is platform-required (SwiftTerm UIView, background tasks, document picker, haptics).

### Code Quality
- Fixed unused nil coalescing warnings in KeysView and CertificatesView.
- Fixed `@MainActor` annotation on TerminalWorkspaceView grid layout init.
- Network monitoring via NWPathMonitor with cellular keepalive recommendations.
- Thermal throttling blocks new sessions on overheating devices.
- Haptic feedback on extra key taps.
- Hardware keyboard shortcuts: ⌘R (reconnect), ⌘W (close), ⌘K (clear).
- VoiceOver labels on all terminal controls.

## 1.1.1

- SSH sessions now survive in-app navigation, so you can leave a connection and return to the same terminal state.
- Improved recovery after short backgrounding with automatic session resume and reconnect handling.
- Added session restore after relaunch, including retained workspace state for active connections.
- Added a Connection Report view with resolved host, authentication, proxy, and last-error details for troubleshooting.
- Improved SSH setup and runtime diagnostics for passwords, keys, SSH config imports, known hosts, and transient network failures.
