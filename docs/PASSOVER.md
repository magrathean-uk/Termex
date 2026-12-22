# Open work and known problems

This page says what is unfinished. Rewrite it when that changes. Tasks are tracked as GitHub issues, rulings are in [DECISIONS.md](DECISIONS.md), and [CHANGELOG.md](../CHANGELOG.md) shows what each version changed. The file is public, so the note at the top of DECISIONS.md applies here too.

## Known problems

- After the server forces a new key exchange (OpenSSH 10.5 with a small `RekeyLimit`), both sides finish it, and then the client sends nothing and the session hangs. This happens with both curve25519 and the hybrid key exchange. It is older than version 6.4.
- When a jump host stops answering, closing a route through it waits until the jump host's own keepalive gives up.
- An agent provider that is a value type makes active forwards report as inactive and leaves closed connections in the pool.
- The time limit for a remote command covers the whole command, not only its start.
- In Force Line Mode, Backspace after Alt with some emoji removes too little, and keys in the Kitty "report all" format are not handled.
- `testLateStartedProbeKeepsItsWindow` and `SSHClientChannelConfirmationTests` depend on real time and can fail on a busy machine.

## What reviews keep finding

1. The fix lands on one path but not on the other path that does the same job.
2. Cancelling, timing out and finishing late are not handled.
3. Host, user and name matching depends on upper and lower case or on spelling.
4. A partial failure loses data.
5. A test passes without the fix.
6. Ambiguous input is treated as safe.
7. Duplicate identifiers trap or are dropped without a word.
