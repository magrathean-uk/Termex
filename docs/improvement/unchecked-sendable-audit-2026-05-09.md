# `@unchecked Sendable` audit — 2026-05-09

Catalogue of every `@unchecked Sendable` declaration in the Termex app + first-party packages (`Termex/`, `Packages/SSHCore`, `Packages/AgentKit`, `Packages/MoshCore`). Vendored forks (`Packages/SwiftTerm`, `Packages/swift-nio-ssh`) are out of scope — they're upstream.

Method: `grep -rn "@unchecked Sendable" --include='*.swift'`, then read the surrounding 30 lines to understand how concurrent access is mediated. Sub-agent dispatched in parallel for the 14 non-NIO sites.

## Summary

| Class | Count | Verdict |
|---|---|---|
| NIO event-loop confined (channel handlers + auth delegates) | 14 | Justified by NIO contract |
| Lock-protected mutable state | 5 | Justified by inspection |
| Actor / single-owner confined | 2 | Justified by inspection |
| Immutable-after-init | 4 | Justified by inspection |
| Test fixtures | 2 | Low risk |
| **Suspicious — lazy-init race** | **2** | **Follow-up A3a, A3b** |

Total: 29 declarations across 30 grep hits (one is a same-line note). 27 justified, 2 hazards.

## Justified sites

### NIO event-loop confined (14)

NIO's `ChannelInboundHandler` / `ChannelDuplexHandler` / `NIOSSHClientUserAuthenticationDelegate` / `NIOSSHClientServerAuthenticationDelegate` types receive callbacks on a single event-loop thread. `@unchecked Sendable` is required because Swift 6's strict concurrency cannot statically verify the single-threadedness; the contract holds at runtime via NIO's pipeline machinery.

| File:line | Type |
|---|---|
| `Packages/AgentKit/Sources/AgentKit/AgentServerHandler.swift:6` | `AgentServerHandler` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1169` | `HostKeyValidationDelegate` (also A2a target — deinit-cancels validator Task) |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1232` | `PasswordAuthDelegate` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1268` | `KeyAuthDelegate` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1297` | `KeysThenPasswordAuthDelegate` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1337` | `NoAuthDelegate` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1514` | `AuthCompletionHandler` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1580` | `ShellChannelHandler` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1636` | `SFTPChannelWriter` (wraps NIO `Channel`) |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1651` | `ExecCollectingHandler` |
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1724` | `SFTPChannelHandler` |
| `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift:266` | `SSHWrapperHandler` |
| `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift:332` | `GlueHandler` (extension conformance) |
| `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift:387` | `SOCKS5Handler` |

### Lock-protected mutable state (5)

| File:line | Type | Mediator |
|---|---|---|
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:1456` | `AuthPromiseBox` | `NSLock` on every access |
| `Packages/SSHCore/Sources/SSHCore/OpenSSHSecurityKeyNIOSSHBridge.swift:316` | `SecurityKeySignResultBox` | `NSLock` on `set`/`result` |
| `Packages/SSHCore/Sources/SSHCore/SSHShellSession.swift:5` | `SSHShellSession` | `NSLock` on `isClosed`; channel access on event loop |
| `Packages/MoshCore/Sources/MoshCoreBridge/MoshCoreSession.swift:12` | `MoshCoreSession` | `NSLock` on FDs, `isClosed`, winsize pointer |
| `Termex/Core/Transfer/SFTP/TransferEngine.swift:57` | `TransferProgressEmissionGate` | `NSLock` on throttling timestamps/counters |

### Actor- / single-owner-confined (2)

| File:line | Type | Mediator |
|---|---|---|
| `Packages/SSHCore/Sources/SSHCore/SSHClient.swift:907` | `SSHConnection` | Owned exclusively by `SSHClient` actor (comment documents) |
| `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift:220` | `PortForwardingServer` | Owned by `SSHClient` actor; `run()`/`close()` are sole mutation paths |

### Immutable-after-init (4)

| File:line | Type | Notes |
|---|---|---|
| `Packages/MoshCore/Sources/MoshCoreBridge/MoshCoreSession.swift:221` | `MoshInvocationResources` | Struct of pointer fields, written once in init, captured by value in dispatch blocks |
| `Termex/Features/Terminal/GPLMoshCoreProvider.swift:34` | `MoshCoreTerminalTransportSession` | Immutable ref to `MoshCoreSession` (lock-protected target) |
| `Termex/Features/Terminal/TerminalTransport.swift:216` | `SSHTerminalTransportSession` | Immutable ref to `SSHShellSession` (lock-protected target) |
| `Termex/Shared/WeakBox.swift:5` | `WeakBox` | Single weak ref, written in init, atomic dereference under ARC |

### Lock-protected app-layer state (1)

| File:line | Type | Mediator |
|---|---|---|
| `Termex/Features/Terminal/TerminalTransport.swift:264` | `LocalTerminalTransportSession` | `NSLock` on `isClosed`, `commandBuffer`, `escapeSequenceBuffer` |

### Test fixtures (2)

| File:line | Type | Notes |
|---|---|---|
| `Packages/AgentKit/Tests/AgentKitTests/AgentKitTests.swift:84` | `RecordingAgentProvider` | Test-only mock |
| `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPClientTests.swift:340` | `ProgressRecorder` | Test-only mock |

## Suspicious — needs structural treatment

### **A3a** — `LiveTransferBackend.session` lazy-init race

`Termex/Core/Transfer/SFTP/TransferEngine.swift:726`. Class is non-actor. Mutable `session` field is lazy-initialized via `sftpSession()` (around line 954: `session = opened`) **without** synchronization. Two concurrent calls to `sftpSession()` can:

1. Both observe `session == nil`,
2. Both kick off SFTP open against the same `SSHClient`,
3. Both write to `session`, leaking one of the two sessions,
4. Or race with a partially constructed session being read by a third caller.

The transfer engine is async-callable from multiple SwiftUI surfaces (Transfers sheet, Files browser, drag-drop). This is a real race.

Fix shape: either (a) wrap the lazy init in an `actor SessionGate` that serializes, (b) NSLock + double-checked init, or (c) convert the whole backend to an actor. (c) is cleanest if call sites can absorb the isolation hop.

### **A3b** — `LiveRemoteFileBrowserBackend.session` lazy-init race

`Termex/Features/Transfers/RemoteFileBrowser.swift:223`. Same shape as A3a: line 291 is `session = opened` without synchronization. Same hazard.

Fix the two together — they should share whatever pattern we adopt.

## Follow-up queue

In priority order:

- **A3a** — `LiveTransferBackend` lazy-init race (above).
- **A3b** — `LiveRemoteFileBrowserBackend` lazy-init race (above).

Everything else in this audit is justified by inspection. If a future change to one of the lock-protected types adds an unlocked code path, the verification gate (`-strict-concurrency=complete`) will surface it because removing `@unchecked Sendable` from a class with mutable state breaks the build until properly synchronized.
