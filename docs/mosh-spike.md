# Mosh Spike

Date: 2026-04-07

## Decision

No-go for Termex 2.0.

Do not ship native Mosh or Eternal Terminal support in the 2.0 milestone. Keep 2.0 focused on SSH plus persistent tmux, reconnect, diagnostics, import/export, and keyboard polish.

## Why

### 1. The current transport stack is SSH-native, not generic

Termex is currently built around an SSH session model end to end:

- `SSHClient.openShell(...) -> SSHShellSession`
- SSH host key validation
- SSH proxy hops / jump hosts
- SSH agent forwarding
- SSH port forwarding
- SSH keep-alive and channel lifecycle

Relevant code:

- `Packages/SSHCore/Sources/SSHCore/SSHClient.swift`
- `Packages/SSHCore/Sources/SSHCore/SSHShellSession.swift`
- `Packages/SSHCore/Sources/SSHCore/SSHForwarding.swift`
- `Termex/Features/Terminal/TerminalSessionViewModel.swift`

Mosh would not slot into this as “just another connection option.” It would require a new transport abstraction above the current `SSHShellSession`, plus explicit product decisions for which SSH features are unavailable in Mosh mode.

### 2. Mosh does not match Termex’s current feature contract

Mosh is useful for unstable interactive shells, but it is not a drop-in SSH replacement. It uses SSH to start the remote session, then moves to UDP. That conflicts with several Termex 2.0 priorities:

- port forwarding is SSH-native and would not carry over as-is
- agent forwarding expectations become different
- jump-host behavior becomes more complex
- diagnostics and reconnect semantics split across SSH bootstrap and UDP runtime

For Termex 2.0, the core user story is already covered better by SSH + persistent tmux:

- run Codex on server
- disconnect
- reopen app
- reattach to tmux session

That solves the continuity problem without adding a second protocol surface.

### 3. Your server is not ready for Mosh or ET today

Observed on `10.8.0.1:40022`:

- `mosh-server` not installed
- `etserver` not installed
- `et` not installed
- Debian package exists for `mosh` (`1.4.0-1+b2`)
- no obvious Eternal Terminal package available from `apt-cache`
- firewall currently allows UDP `{ 500, 1194, 4500, 51820 }`
- Mosh’s UDP range is not open

Commands used:

```bash
ssh -p 40022 bolyki@10.8.0.1 'command -v mosh-server; command -v etserver; command -v et'
ssh -p 40022 bolyki@10.8.0.1 'apt-cache policy mosh; apt-cache policy eternalterminal'
ssh -p 40022 bolyki@10.8.0.1 'sudo nft list ruleset'
```

So even a local proof-of-life would require:

- installing `mosh`
- opening UDP ports for Mosh
- deciding whether that exposure is acceptable on this server

That is already more operational work than a 2.0 spike should take on.

### 4. Eternal Terminal is not a better 2.0 escape hatch

Eternal Terminal is more attractive than Mosh in one way: it stays TCP-based and explicitly markets tmux-friendly recovery. But it is still a separate transport with a smaller ecosystem and weaker packaging story in the current target environment.

For Termex 2.0, ET would still require:

- a second shell transport implementation
- separate connection/auth/runtime handling
- product decisions for how ET interacts with forwarding, jump hosts, host trust, and diagnostics

That is still outside the correct 2.0 scope.

## External Findings

- Blink Shell ships Mosh support, but its repo and build surface show this as a substantial transport capability, not a tiny add-on: <https://github.com/blinksh/blink>
- Mosh is designed around SSH bootstrap plus UDP runtime and requires server-side installation / UDP access: <https://mosh.org/>
- Eternal Terminal is a separate protocol that emphasizes persistent TCP sessions and tmux friendliness: <https://eternalterminal.dev/>

## Product Call

For Termex 2.0, the right reliability stack is:

- SSH
- persistent tmux
- aggressive reconnect
- route restore
- diagnostics

Not:

- SSH
- plus Mosh
- plus ET
- plus feature-compatibility exceptions everywhere

That would dilute the milestone and make reliability worse, not better.

## Revisit Criteria

Revisit native Mosh or ET only after all of this is true:

1. Termex has a transport-neutral shell session interface instead of hard-wiring `SSHShellSession`.
2. The app can clearly present per-transport capability differences.
3. There is a deliberate product choice for which features are disabled outside SSH.
4. A target server profile exists where installing and exposing the extra transport is acceptable.
5. The SSH + tmux path is already boringly reliable.

## If Revisited Later

Preferred order:

1. Introduce a generic terminal transport protocol in app/core code.
2. Keep SSH as the reference implementation.
3. Add Mosh only as an explicit per-server transport mode with warnings:
   no SSH forwarding parity, extra server requirement, extra firewall requirement.
4. Evaluate ET only if there is a concrete reason to prefer TCP-based roaming over Mosh.

## 2.0 Outcome

Cut native Mosh and ET from Termex 2.0.

Spend that time on:

- tmux resume hardening
- reconnect polish
- diagnostics bundle quality
- port-forward resilience
- keyboard and terminal UX
