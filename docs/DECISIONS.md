# Decisions

These rulings still apply. Read the group you are about to change. Add a new ruling at the end of its group with the next free number, and rewrite or remove the old one when a new ruling replaces it. Git keeps the history.

This file is public. Leave out quotes from private conversations, names of people, machines, accounts and other projects, local paths and store identifiers.

## Product

- **D78.** Termex is free and MIT-licensed. It has no purchase, trial, restore or entitlement path, and every feature is available to everyone. Demo mode stays.
- **D80.** Anonymous usage data is always on, with no setting. The only switch is Magrathean's remote one: without its permission nothing is sent, and an answer is reused for 24 hours at most. The rules on scrubbing, noise and identifiers do not change. Debug builds send nothing.
- **D11.** Versions are tagged in Git and have no GitHub release. The releases under `mosh-source-<version>` hold the source of the Mosh library that earlier versions contain. They stay, and no new one is made.
- **D7.** Hosted CI is switched off, except the code scanning in `.github/workflows/codeql.yml`. Checks run on the developer's machine.
- **D81.** A server that is added in the form or in the first-run setup keeps a persistent tmux session. Saved, synced and imported servers keep their value, and the default in the data model stays off.
- **D82.** Downloads go to Documents/Downloads, which the Files app shows. Nothing else may be saved in Documents.
- **D83.** While demo mode is on, the store opens without iCloud, and demo transfers never run against a real server.
- **D95.** Mosh was removed as a feature on 26 December 2026, so the app is MIT with no GPL part. A server saved with it connects over SSH, and the person is told once. The stored value `mosh` is rewritten only when the person saves that server, because an older version on another device would get the change through iCloud.

## Terminal input

- **D16.** In Force Line Mode, nothing typed or pasted reaches the server before Enter. A paste joins the pending line with its line breaks. Cursor and function keys are dropped and the pending line stays. Replies that the terminal must send by itself, such as a cursor report, pass at once. Tab is ignored while text is held. Held pasted text is sent with or without paste markers by the mode that the terminal is in when Return is pressed.
- **D17.** `CSI 1;m R` counts as a cursor report, although Shift+F3 and Shift+F15 can look the same.
- **D45.** Alt+Enter in Force Line Mode sends the pending line and then ESC CR, so a locked Alt key never loses the line.
- **D46.** In Force Line Mode, only a lone ESC or a complete known escape sequence keeps its usual effect. Any other input that starts with ESC is an Alt key: it joins the pending line, ESC with Backspace deletes in that line, and repeated ESC counts once.
- **D84.** A paste or snippet whose line breaks would run commands is shown first when the program has not switched bracketed paste on. A server's write to the clipboard is always reported, and text over 1 MB is refused.

## Connections

- **D30.** Jump hosts never get agent forwarding, because they only carry the connection to the next host.
- **D60.** A session forwards only an agent that its own caller supplied. Connections are shared only between sessions with the same agent.
- **D36.** Opening a shell, SFTP or command channel counts as successful only when the server confirms the channel.
- **D44.** Every setting comes only from the `Host` blocks that match, negated patterns included, and `IdentityFile` and forward lines add up over all of them. A block in an included file also needs the `Host` or `Match` line that its `Include` stands under. A configuration that contains a `Match` block resolves `ForwardAgent` to no, because Termex evaluates only `Match all`.
- **D47.** A default key name such as `id_ed25519` never takes the place of a key that was selected by hand.
- **D71.** The host name, user and port saved with a server win over an imported `ssh_config`, as command-line values do in OpenSSH. The config supplies only what is left open: the address when the saved host name is itself an alias, the port while the saved port is 22, the jump host when none is chosen, and the other options of the block that matches the server's name or host.
- **D61.** On a server that answers keepalives but never confirms a channel, waiting channels can pile up. This is accepted, because closing the shared connection would end other sessions.
- **D85.** The tmux start is one fixed command that runs on the terminal and reads its script from there, because a command line is visible to other accounts. Only when the server runs no commands is that line typed, once and without any value. A command that runs but never answers gets nothing typed into it.
- **D86.** DNS never answers the question about a host key. The SSHFP check only says what the signed records know, and a stored key decides before any lookup.
- **D87.** A typed password goes only to the host that refused the login, the destination or one jump host.
- **D88.** A forward that other devices could use starts by itself only after the user has agreed once on this device.
- **D90.** `PasswordAuthentication`, `PubkeyAuthentication` and `PreferredAuthentications` in an `ssh_config` remove login methods only in Auto mode, because the mode saved with a server wins. `HostKeyAlias` is reported as unused and not applied.

## Import, archive and sync

- **D20.** The login target is the whole route: each jump host and the destination. If an import changes the route, a saved password stays bound only when the archive contains it.
- **D21.** An import never deletes a password from the Keychain. The worst case is one more password prompt.
- **D20.** A stored key's secret is written only by imported material that matches that key. Other copies with the same identifier are skipped and listed.
- **D33.** In a trusted-host import, a malformed `[host]:port` is refused, user names match exactly, and a change of key algorithm counts as a conflict.
- **D35.** When a jump host cannot be resolved, connecting and saving stay blocked until the user picks a jump host or a direct connection.
- **D37.** Applying an `ssh_config` entry without a jump host means a direct connection.
- **D32.** With iCloud sync on, a reference to a missing record is removed only when no import is running, one has succeeded since launch, and the reference was already missing in an earlier launch. A reference kept by mistake shows a missing link. One removed by mistake loses data on every device.
- **D51.** When two synced records have the same identifier, code keeps the first and does not trap.
- **D91.** A new or cleared `ssh_config` that changes the login route of a server clears its link to the saved password, as an archive import does. The password stays in the Keychain. An Include that opens no file is no error, but the app names it.
- **D92.** Later additions to the archive are optional fields in the present payload version, so that released versions still read it. An absent value means "not known", never "empty". Exports use 500,000 rounds until versions that accept more have been out for one or two releases. The minimum password length applies to exports only.
- **D93.** The app lists secrets that no record uses but never deletes them by itself: a record may still be in iCloud or in the file of an earlier version.
- **D94.** The records of Termex 2.x and 3.0 are brought across without asking only when this version has not opened its own stores before. Later a missing record may have been deleted on purpose, so the app asks. The old file is never changed.

## Diagnostics

- **D22.** Never leaking comes before keeping the structure. An unclear value is redacted to the end of its quoted string or line.
- **D23.** A header value counts as a quoted string only when that is certain: the header is a quoted JSON key, or the whole line parses as JSON. Otherwise it is masked to the end of the line.
- **D22.** In remote paths, only `~/`, `$HOME/` and `${HOME}/` expand. Another variable or `~user` at the start is refused, and everything else is a plain name.
