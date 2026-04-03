# Release Notes

## 1.5.0

### Terminal Robustness
- **Fixed terminal display corruption**: Terminal now opens with the correct dimensions matching your device screen instead of hardcoded 80×24. This eliminates the content reflow glitch that caused garbled TUI output (htop, vim, mc).
- **UTF-8 stream safety**: Added a stateful UTF-8 stream decoder that buffers incomplete multi-byte characters at SSH chunk boundaries. CJK characters, emoji, and accented text now render correctly even when split across network packets.
- **Updated SwiftTerm** to latest release (1.12.0) with improved escape sequence handling, wide character rendering, and performance fixes.
- **Font fallback chain**: If your chosen terminal font is unavailable, Termex now falls through Menlo → SF Mono → system monospace instead of silently switching to a proportional font.
- **Pixel-accurate resize**: Terminal resize events now include pixel dimensions for programs that support pixel-level rendering (e.g., sixel graphics).
- **Increased transcript buffer** from 512 KB to 2 MB for longer scrollback history.

### Security
- **Clipboard paste sanitization**: Pasted content is now stripped of ANSI escape sequences to prevent terminal injection attacks (title spoofing, screen clearing, cursor manipulation).
- **Keychain error surfacing**: When Keychain access fails (device locked, permission denied), Termex now logs the specific error and surfaces a clear message instead of silently failing authentication.
- **Session limit**: Maximum 10 concurrent terminal sessions. Memory warning observer evicts disconnected sessions to prevent OOM.

### Performance & Resilience
- **Network monitoring**: NWPathMonitor integration detects WiFi/cellular/offline transitions. Recommends aggressive keepalive on cellular.
- **Thermal throttling**: Monitors device thermal state and blocks new sessions when the device is overheating.

### UX Improvements
- **Haptic feedback** on extra key taps (light impact) for tactile confirmation.
- **Clipboard copy**: Text selection in terminal now copies to clipboard (was previously a no-op stub).
- **Hardware keyboard shortcuts**: Cmd+R (reconnect), Cmd+W (close session), Cmd+K (clear terminal).
- **Accessibility**: VoiceOver labels and hints on all extra keys, reconnect button, and terminal controls.

### Architecture
- Dynamic terminal sizing passed through SSH channel open (eliminates initial 80×24 → device size reflow).
- Structured Keychain error reporting with `LocalizedError` conformance.
- Session store with bounded capacity and memory pressure handling.
- Network and thermal monitoring services.

## 1.1.1

- SSH sessions now survive in-app navigation, so you can leave a connection and return to the same terminal state.
- Improved recovery after short backgrounding with automatic session resume and reconnect handling.
- Added session restore after relaunch, including retained workspace state for active connections.
- Added a Connection Report view with resolved host, authentication, proxy, and last-error details for troubleshooting.
- Improved SSH setup and runtime diagnostics for passwords, keys, SSH config imports, known hosts, and transient network failures.
