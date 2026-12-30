# Changelog

Termex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept with the
release metadata, not here.

## Unreleased

- Mosh is removed. Servers that used it connect over SSH with their other settings unchanged, tmux sessions made over
  Mosh are still found, and Termex says so once. The app now contains no GPL code.
- A setting in an `ssh_config` that has only a comment after it is read as not set. Before, the comment or the next line
  could become its value. Lines with non-breaking spaces are read like others, and a comment after `Port` is allowed.
  A port or a yes with an open quotation mark is refused, and `ForwardAgent` without a value means no.
  Termex reads values as OpenSSH does: comments, both kinds of quotation marks, backslashes, line ends, decimal ports,
  `ssh://` jump hosts and `ClearAllForwardings`. `%h`, `%n`, `%p` and `%r` in a jump host are filled in. A line that
  looks like a misspelt `Host` or `Match` is refused. A host is refused when a `Match` block that may apply sets its
  `HostName`, `User`, `Port` or `IdentityFile`. A config over 512 KB or with more than 2,000 blocks is refused.
  An empty `ProxyJump` leaves later routing directives available, and literal percent text in `IdentityFile` substitutions
  stays literal when the saved server supplies a missing login field.
- Import Tailnet drops its devices when the tailnet or the token is edited, and a late answer to an older request is
  ignored, so only devices of the tailnet on screen can be imported. Closing the form ends a running request.
- In Demo Mode, a local forward is shown as active, counted and offered for preview only once its preview can be opened.
  One that cannot start, or that stops later, says so and can be retried.
- Termex no longer freezes in rare cases while it stores whether usage counts may be sent.
- SSH connections survive a key change that the server asks for, a refused command, a slow upload and a half-closed
  forward. AES-GCM with plain HMAC names and RSA keys on servers other than OpenSSH are accepted. A jump host that
  stopped answering no longer delays closing the route.
- A session that shares a connection being opened by another one, such as a file transfer, shows the login message of
  the server too. A shorter keepalive interval starts with a fresh count, so an older keepalive that was not answered
  no longer closes the connection early.
- A server's own login method, keys and jump hosts win over the imported `ssh_config`. A `ProxyCommand` or a jump
  host in a `Match` block that Termex cannot follow is refused instead of ignored. Revoked host
  keys are not imported.
- Filling a server form from an SSH config entry without a jump host always gives a direct connection. Before, a jump
  host that was chosen earlier could come back.
- `ForwardAgent No` and `ForwardAgent false` in an imported `ssh_config` now keep agent forwarding off. Before, only
  `no` in small letters did. Yes and no are read in any letter case for `IdentitiesOnly`, `PasswordAuthentication` and
  `PubkeyAuthentication` too. A `ForwardAgent` with the path of an agent socket is off, because Termex cannot use that
  agent.
- A port forward from an SSH config entry that you remove in the first-run setup stays away.
- A tmux session is still found after the host or user name of its server changes. A lost session keeps retrying while
  the app is in front, and a memory warning ends only sessions that had already stopped.
- A new snippet is not saved in the wrong place when the order of the others cannot be read: Termex reports the error and
  keeps what you typed. Adding or duplicating a snippet also works when the last one has the highest possible order number.
- When the server cannot attach the tmux session, a return to the app no longer connects again by itself and hides why,
  and a port forward that does not stop no longer blocks Reconnect. Retry starts a failed forward once, and one that
  starts after its shell has ended is closed again. A plain shell that is lost while the app was away reconnects also
  when its last output arrives late.
- Pasted text loses its control characters, and keys and snippets go only to panes that this window shows. The extra
  keys act at once and repeat while held.
- VoiceOver and Switch Control name each switch in the Extra Keys settings and skip the preview, whose keys do nothing.
  Settings counts only the keys that the terminal shows.
- When two synced records share an identifier, the command palette lists only the first one, also before you type a
  search. The command in a snippet row is always the one that is sent.
- Search in the terminal shows the part of a long line that holds the hit, and finds its row in the terminal again.
- Terminal output can no longer crash the app or use up its memory with images, compressed data, unfinished control
  strings or row operations. Images are drawn the right way up, and new output no longer clears the selection.
  Narrowing the window after certain output no longer reads outside a line, and only common picture formats are drawn.
- An imported SSH config that cannot be removed stays listed, and Termex says so. Before, it could stay in use after the
  screen showed none.
- Sixel pictures without colour settings are drawn. A faulty Kitty picture with an id or a number gets an error reply,
  and one that would cover more than 16.7 million pixels is refused.
- Replacing a remote file keeps its owner, group and permissions and follows symbolic links, and the file is never
  readable for more accounts while it is being replaced. Uploads continue from the last confirmed byte, one dropped
  connection no longer fails the queue, and waiting or paused transfers can be cancelled.
- Files and folder transfers report a read failure in an incomplete remote directory listing, even when the server
  sends its replies out of order.
- Resuming a folder download handles entries that changed between files and folders. A failure removing an obsolete
  staged item leaves the existing destination intact.
- Large resumable uploads bound the data queued beyond an unanswered write. Folder uploads compute the folder
  manifest without hashing each file.
- Termex no longer opens the store of 3.0.0 when it could not copy it first, for example on a full disk. It says so and
  offers another try, because opening it would lose the trusted hosts.
- A file or folder called `.partial` can be uploaded, and a copy of it that was cut off is not taken for the whole file.
- Wipe All App Data names every device that it reaches, stops transfers first and removes transcripts and temporary
  files. A finished download stays, even when its name looks like that of a temporary file. Deleting a key asks first
  and names the servers that use it. An archive import leaves out, and names, servers with an impossible port and keys
  that do not match the ones on this device.
- Records of Termex 2.x and 3.0 come back without a question only if neither store of this version was there before.
- Nothing connects before App Lock is unlocked. Diagnostics are redacted from the text without its colour codes, and
  preparing them no longer freezes the app.
- A password that an archive import brings for a changed destination no longer shares its Keychain entry with the old
  one, so another device cannot send the old password to the new host.
- An archive export that would be too large to import again is refused, and the app says what to shorten. Before, it was
  offered as a finished backup.
- Device Conditions in the connection details also counts an expensive Wi-Fi network, such as a personal hotspot.
- Disconnecting a shell that no tmux session keeps asks first, in the terminal, the workspace and the server list.
  Cmd-W in a workspace and Disconnect in the list at the session limit ask too, and name the server. A startup snippet
  that still needs a value is not sent, and the app says which value is missing.
- Leaving Demo Mode removes only samples that still have every value they came with. A changed forward, order, tmux or
  snippet setting now keeps the sample, and an edited sample workspace keeps its servers.
- Demo mode keeps your edits and uploads when setting up its sample files was interrupted, and adds only what is missing.
  If that fails, the demo terminal, Files and transfers say so and try again.
- When the samples cannot be removed, Demo Mode stays on and says so, and nothing is lost: samples, workspaces and the
  last opened screen stay as they were until Exit Demo Mode works.
- A keepalive outside 5 to 3600 seconds is refused in Edit Server. An older saved value is kept within that range
  when it is used, and 0 means no keepalive.

- Mirrored diagnostics keep the newest complete lines when the log is trimmed at an exact line boundary.
- Clearing or resetting the terminal preserves a UTF-8 character arriving in multiple chunks. Clear and Reset
  in a workspace affect the terminal only from the window that owns it.
- After saving an editor copy, changes to its exact UTF-8 bytes still count as unsaved edits.
- A cancelled shortcut no longer interferes with a replacement request. Key generation locks the inputs after
  saving, and credential repair refuses to replace an existing secret it cannot read.
- Unused Secrets offers a retry when it cannot list Keychain items.

### Connections and login

- The host, user and port saved for a server win over an imported SSH config. The config still supplies the port while
  yours is 22, the address behind an alias, and a jump host when you have not chosen one.
- An imported SSH config is read as OpenSSH reads it: excluded hosts (`Host * !name`), settings before the first `Host`
  line, included files inside a `Host` block, and the `IdentityFile` and forward lines of all matching blocks. Import
  your config again to get this for included files. Termex names what it does not use.
- An error at a jump host names that jump host, and a password you type goes to that host only. If a new config sends a
  saved server to another place, its saved password is not used there.
- Private keys in PEM files work: RSA (PKCS #1), elliptic curve (SEC 1) and unencrypted PKCS #8. A damaged key no longer
  stops the other keys and the password from being tried.
- Servers that ask for a password first and a key second work, and so do servers that announce SSH-1.99. When a server
  accepts only keyboard-interactive login, Termex says so.
- Servers that allow only `aes128-ctr` with a SHA-512 MAC are no longer refused with "Algorithm Mismatch".
- SSH connections use strict key exchange, the protection against the Terrapin attack, with servers that support it, and
  SHA-2 before SHA-1 for RSA host keys.
- Cancelling Face ID for a Secure Enclave key moves on to the next key or the password, and other sessions keep running
  while Termex waits for Face ID or a security key.
- SSHFP Check no longer trusts a new host key on its own. Termex always asks, and says what DNS knows about the key. It no
  longer blocks servers whose key you already trust, and it applies to jump hosts too.
- If a server cannot prove its identity, Termex warns that the connection may be intercepted and tells you to keep the
  stored host key. A server with several host keys is asked for the type that you already trust.
- With several windows, each one shows its own host-key question, and the question names the jump hosts of the connection.
- A long session no longer asks for the host key again, a connection that is gone takes its question with it, and one
  through a jump host ends at once when the network path is dead.
- A command that passes its time limit is no longer started a second time. A server that prints faster than the terminal
  can show no longer fills the memory. An impossible port gives a message instead of closing the app.
- Ending an SSH connection releases local and dynamic ports even when a listener was still opening.
- A forwarded agent stops using a key when its passphrase leaves the passphrase cache, unless you saved the passphrase.
  The connection report lists the keys that are offered and why others are not.
- A password typed after a failed login also serves the automatic reconnects until you disconnect, and can be saved.
  When the device is locked, Termex says that a saved password cannot be read now instead of calling it missing.
- Saving a server form keeps sign-in settings that another window or iCloud changed while the form was open, unless you
  changed them in the form too.
- A typed password is not saved when the server got another password, or was switched to keys, during the login.
- Deleting a trusted host also stops new sessions from using a connection that is already open. A server that signs with
  another host key algorithm than the agreed one is refused.

### Sessions

- New servers keep one tmux session alive by default, so work survives a dropped connection. Existing servers keep their
  setting.
- Persistent tmux sessions work with every common login shell, including fish, csh and tcsh. Termex no longer types its
  start script into your shell. The server needs tmux 2.2 or later.
- Leaving tmux with its detach key, or typing `exit` in a plain shell, ends the session quietly instead of being reported
  as a lost connection. A session that you renamed on the server is found again.
- Startup Environment values reach every window of a new tmux session and no longer leak into others. The server form
  preserves trailing spaces and tabs in a value.
- Idle Session Timeout works in tmux sessions: only your own input counts there.
- After a restart every window returns to its own screen, also on iPhone after the app was swiped away. tmux sessions that
  no window opened again are listed under Sessions to Resume.
- A workplace no longer uses up sessions for servers that it does not show, and a session that you add to it comes back
  with its window.
- When an unavailable server cannot be removed from a workplace, its pane and its place in the workplace both stay, and
  you can try again. Before, the server could still disappear later.
- Tap the title of a terminal to switch to another running session. With a hardware keyboard, use Command-Shift-[ and
  Command-Shift-].
- After a drop without tmux, Termex says that you are in a new shell. Returning without a network waits for the network
  instead of ending the connection, and a declined host key or a refused login is not repeated after switching apps.
- Termex notices that tmux has stopped, or that a startup command failed, also when the network delivers that report
  in two pieces. Internal text no longer shows on the screen then.
- A connection that drops again just after a reconnect keeps its status text, which an older timer could clear.

### Terminal

- A paste whose line breaks would run commands at once shows a preview and asks first.
- An extra-key tap works immediately after scrolling cancels a held key.
- When a server copies text to the clipboard, Termex shows what was copied and lets you clear it.
- Force Line Mode: Tab no longer clears the line, Backspace removes a whole emoji or accented letter, also when one part
  was typed and the other pasted, and the key tray shows the held lines. Show Text counts for the line on screen only,
  so the next one, which can be a password, starts hidden. The text is hidden again when you leave the app, so the app
  switcher does not show it.
- The Files button of the key tray no longer grows over the edge of the screen and over Show Text, where a tap opened the
  Files menu.
- The Transfers list stays smooth with a long queue, because it is sorted once for each update.
- The question about held text that is left when Force Line Mode goes off names only the number of lines. The text,
  which can be a password, is shown after Show Text and hidden again when you leave the app.
- Transcript search keeps your query when you close it and finds matches in text that remains after the start of a line
  has been trimmed.
- One very large piece of output, such as a big local file, no longer empties the transcript. Its newest part stays.
- The ISO Latin 1 encoding option works, for what the terminal shows and for what you type.
- A link whose text names a different address than the one it opens asks first.
- Large photos shown inline appear as a smaller copy, and programs can no longer ask which characters are on the screen.
- Snippets can contain templates such as `{{.Names}}` for Docker, Helm or Ansible. A backslash before `{{name}}` sends the
  braces as written. A snippet with several lines that is only meant to be typed is shown first.
- A snippet that you confirm in a workspace skips a session that moved to another window, closed or restarted while the
  question was open, and Termex names it.
- In the snippet editor, a generated command no longer replaces what you typed while you waited for it.
- Keyboard shortcuts no longer act on a terminal behind a prompt or while Termex is locked.
- When the snippet of a Siri or Shortcuts request cannot be loaded, Termex says so and asks you to run the shortcut
  again. Before, it said that the snippet no longer exists.
- In the demo shell, `touch` and the backup script say so when a file cannot be created, and `>>` no longer replaces a
  file that it could not read.
- In a workspace, the keyboard no longer jumps to a pane that you have already left again, or away from one that you
  tapped after a restart.

### Files

- Downloads are saved in a Downloads folder that you can open in the Files app. Finished downloads can be opened with
  Quick Look, shared, saved elsewhere or deleted from Transfers.
- Folder transfers copy several files at a time. One unreadable file no longer ends the transfer, and Transfers names what
  is missing. A paused folder download keeps the files that have arrived, including when the server cannot say
  whether the path is a folder.
- An upload names a folder on your device whose contents cannot be read. Before, it was taken for an empty folder and the
  upload counted as complete.
- Choosing a large file no longer freezes the app, and failed or cancelled uploads leave no hidden files on the server.
- Cancel also stops a transfer at once while Termex reads a large file on your device again to check it.
- After you change the address of a server, new transfers use the new one, and waiting ones stop until you press Retry.
  One that you chose while another address was set stops as well when you change the address back.
- Files no longer deletes an item that has changed between file, folder and link since the saved list you see was made.
  It shows the new item and asks you to delete it again.
- If the server cannot check a download, Replace keeps your existing file and saves the new one beside it. A log that
  keeps growing can be downloaded.
- Retry on a failed transfer asks again before it replaces a file, also after Replace All. Only a transfer that stopped
  because Termex closed keeps its answer. A Replace All for downloads that cannot be checked no longer counts for files
  or folders that would really be replaced.
- Cancelling one transfer also withdraws its question about an existing file, so the next transfer can start. An answer
  that comes too late does not count for the other files.
- Unsaved text in the remote editor survives when iOS ends Termex in the background. When two windows edit the same file,
  the text that was changed last is kept, and saving or discarding the other text no longer removes it.
- When transfers with two servers finish in the background, Termex gives the rest of its background time back to iOS after
  the last one.
- In the local terminal and the demo, `cat` shows the files that it can read when another one fails. In the demo, nothing
  that follows `exit` in the same input runs.
- Files opens only the entry that you chose last, also when the server answers slowly for an earlier link.
- File names with hidden or direction-changing characters show them, and Mode keeps the setuid, setgid and sticky bits.
- A new folder is created only in the folder where you confirmed it. If you open another folder while Termex refreshes a
  cached one, New Folder, Rename, Delete and Mode are cancelled with a message.
- Uploads from the terminal show the server and the folder first. In a persistent tmux session they go to the folder of
  the current pane. Termex says when the chosen files cannot be read from their provider, and a new choice or leaving the
  terminal drops an earlier one that still waits for its folder.
- Dismissing the upload confirmation with a swipe cancels the pending batch.
- Replacing a downloaded folder no longer mixes old and new files when it is interrupted or when a file cannot be
  replaced. Transfers lists unfinished and failed transfers of servers that are not connected, and excludes demo
  transfers whose removal could not be saved.
- Unfinished transfers are reachable with an empty server library. When removal fails, the transfer stays visible
  and can be removed again. A successful removal updates the attention count in every window.
- Transfers follows Reduce Motion. After the large-transfer warning is turned off, the terminal confirms the upload
  destination with the usual size and file details.

### Servers, forwards and first run

- Add Server and Edit Server have Test Connection and Generate Key, start with the name and address, name an invalid
  environment line, and ask before they discard changes.
- Generate Key in a server form selects only the key made in that sheet. Before, Cancel could select another key when
  the list of keys could not be read, or when a key arrived from elsewhere meanwhile.
- Changing a snippet also changes what your servers run at startup.
- An open Settings screen follows a font size that you save as the default in another window. A zoom saved as the default
  is rounded to a whole size, so that Settings shows the size that the terminal uses.
- Port forwards that other devices on your network could use show a warning and ask once before they start. A running
  forward can be saved to its server, and Dynamic says that it means SOCKS5.
- The web preview says which address was blocked when a site leads outside the tunnel, instead of loading for ever.
- Closing Port Forwards while several previews are starting no longer lets one of them open later.
- The first screen has "I already use Termex", to import an archive or turn on iCloud sync.
- The file picker for a key or certificate in a server form closes also when the file provider returns no file.
- Importing an SSH config reads and resolves its entries away from the form and shows the committed list without
  reading the file again.
- Server forms stay usable while a file provider supplies a chosen key or certificate. Leaving the form or choosing
  another file discards the earlier read.
- The first-run setup saves chosen keys in a fixed order, respects Reduce Motion, no longer moves the cursor out of a
  field that you tapped, and Done closes the keyboard for every field. Going back ends a running connection test, and
  importing another SSH config drops an earlier result, also in Edit Server.
- Importing known_hosts pins every name on a line, refuses damaged keys and says why entries were skipped.
- Installing the shell integration again replaces an older version in place.
- Starting or stopping a remote forward no longer waits for ever for a server that does not answer. A port that the server
  opens after that is closed again.
- Port forwards added by hand survive a second drop, a stopped one stays in the list, and one that you changed or removed
  in the server settings is no longer replaced by the one from the SSH config.
- Refreshing Shared Servers no longer lets a late answer of the earlier search replace the new list or show its error.
- Duplicate Server copies a server with its settings and password. Quick Connect accepts user names with an @ sign.
- Going back while a server opens stops the search for it at once, so opening it again no longer shows an old result.
- Siri and Shortcuts offer a server or snippet once, also when sync left two copies of it, and an older request no longer
  replaces a newer one.
- While App Lock is on, Siri and Shortcuts show only names. Turning App Lock off needs Face ID, Touch ID or your
  passcode, and VoiceOver can no longer read a sheet behind the lock.
- A window that closed or went to the background while the device was locked no longer brings its sessions back when
  the device is unlocked.

### Keys, archives and your data

- Updating from Termex 2.x brings your servers, keys, certificates, workplaces, snippets and trusted hosts across. If you
  updated earlier and they are still missing, Termex asks whether to bring them back.
- A Termex archive carries every setting of a server, the snippets and the public keys of known hosts. Exporting needs a
  password of at least 12 characters. Older archives still import, and the summary says what they do not contain.
- Tap a key to change or forget its passphrase or to import its private key again. Passwords and keys that nothing uses any
  more are listed under Unused Secrets.
- Import Key, Re-import Key and Import Certificate say why a picked file could not be opened. Before, nothing happened
  when the file provider failed.
- Deleting a server that others use as a jump host no longer switches those servers to a direct connection.
- Links between servers, keys and workplaces are no longer lost when iCloud sync is switched off too early.
- Choosing a file in Import Key, Re-import Key or Import Certificate no longer overwrites text that you change right
  after, or clears a newer error. Save cannot store the older text in that moment.
- Wipe All App Data shows its result, and says so when a password or key could not be removed.
- Settings shows when iCloud last synced or why it does not, and names everything that is copied. Demo Mode can be started
  from Settings, no longer uses your network and never sends its samples to your other devices.
- In Demo Mode, an upload that fails or is cancelled leaves the existing file or folder as it was. Overwriting a folder
  replaces the files with the same name and keeps the others, as on a real server. A file never replaces a folder, or
  the other way round.
- With iCloud sync on, changes from your other devices also arrive while Termex is open.
- A server in the list keeps its warning about a missing password or key when its record is loaded again.
- Shared diagnostics hide secrets also when a terminal row ends inside their name, and the bundle describes what it holds.
- Two windows can export a Termex archive, a diagnostics bundle, a transcript, known hosts or the SSH config at the same
  moment. Closing one share sheet no longer removes the file of the other.
- Termex no longer claims to be available in French, German, Spanish, Japanese and Chinese, because it has no translations.
- In the demo shell, `cp` and `mv` refuse a target that is the source, lies inside it or contains it. Before, the source
  could be deleted. A copy or move that fails leaves the existing target as it was.
- When Termex cannot read its own saved keys, certificates or servers, it says so. Before, a connection could fail as if
  a key or the jump host had been deleted, or offer a key without its certificate.
- When a new Tailscale API token cannot be saved, the saved tailnet name stays with its old token, and Termex says so when
  a saved token cannot be deleted.
- A trusted host key of an earlier version that you delete no longer comes back when Termex could not remove its old
  copy of the data.
- In the demo shell, `head` and `tail` answer a line count that they cannot use with an error. Before, a negative count
  closed the app.
- Deleted session events no longer come back after a restart, and a diagnostics bundle that was being prepared is not
  handed out after the diagnostics were deleted or its screen was closed. Termex says when some could not be deleted.

## 2027.1.1 (build 34), in App Review

- Launch no longer freezes on device. Re-registering a window with the same scene session wrote an unchanged
  value that still notified observers, so the root view re-rendered in an endless layout loop and iOS killed the
  app. App Review rejected build 33 for this on 20 December 2026.
- Restoring a terminal never replaces a tmux session that still has a live pane in any window. If the saved
  session has ended, Termex says so and offers to start a new one instead of starting one silently, and only a
  real reattach is reported as resumed (#57).
- The remote file editor only allows Save after the file has loaded. A failed or non-UTF-8 read shows the reason
  with Retry; a changed, missing or unknown remote version blocks the write and offers Reload, Keep a Copy or a
  confirmed Overwrite Anyway. Close and swipe ask before discarding edits (#58).
- A download or editor read that ends early is reported as a failure instead of saving a truncated file;
  resumable downloads keep their partial for Retry. Saved passwords, passphrases and key secrets are deleted
  only after the change that removes them has been saved (#47).
- Host verification and key identity prompts stay readable in the window that asked for them. One unreadable key
  no longer fails the whole connection, and a bad key is reported instead of falling back silently (#47, #77).
- Returning to a suspended terminal shows a connection check before reconnecting (#60). Shell type, connection
  state and recovery actions match across panes (#59).
- Named workplaces restore with their identity, pane order and focused pane (#62). Each iPad window keeps control
  of its own terminal presentation, with Disconnect or Close Session named for what it does (#61).
- Snippets show which panes they go to and how they are inserted (#63). Shortcuts report progress and outcomes
  against the terminal they were meant for (#83).
- Uploads confirm the whole batch and keep their destination (#79). Queue status, completion actions and download
  routes are consistent (#80), progress updates are coalesced without delaying completion (#81), and the dashboard
  no longer repeats credential checks or queue sorting on every update (#72).
- Cached folders are marked as cached, and the latest file action's result is kept (#78).
- Live Activities match the real work and say how fresh they are (#84).
- Port forward counts are accurate and web preview has a recovery state (#82).
- Quick Connect shows the resolved destination and saving is an explicit step (#73). Sample profiles stay
  recognisable after leaving demo mode (#76). Onboarding checks stay current and server setup matches editing
  (#74). Discovery and import report the same outcomes from every source (#75).
- Settings, startup recovery and maintenance actions say what they will do (#86).
- The dashboard puts working sessions and useful search results first (#71). Every command palette result has a
  matching action (#69).
- Terminal: text selection is protected from gestures and zoom stays local (#66); extra keys repeat reliably and
  show the input mode (#67); keyboard commands are discoverable and clearing keeps the terminal attached (#68);
  transcript search is accurate during live output (#70); keys, Files and transfer progress share one recovery
  row (#64); cells, wide glyphs and line drawing stay aligned across renderers and displays (#92); selection handles and drags
  match in both renderers (#93).
- Terminal rendering: redraw work is bounded and renderer resources are released on close (#90), glyph and image
  storage is bounded across panes (#91), small updates keep adaptive buffering (#89), processing time is shown
  apart from frame delivery (#88), and the active renderer and fallback are reported (#87).
- The terminal settings preview shows the effective font, ANSI colours, cursor and selection together (#94).
- Native chrome, technical labels, counts and artwork are consistent across compact and wide layouts (#85).
- Workspace panes size to the window and the pane that receives input is highlighted (#65).

## 2027.1.0 (build 32), released 19 December 2026

- Anonymous usage counts (opens per day, setup size in buckets, auth mix, connection success, session length
  buckets, SFTP, tmux, port forwards and snippets used, the first launch and the number of failed connections),
  with the app and system version, device class, language and region, go to Magrathean's own statistics server (Umami), with no
  user, install or device identifier, no IP address and never hostnames, commands or keys. They are always on
  and anonymous, with no setting; only Magrathean's remote switch can stop all uploads. Crash reports stay on the device (MetricKit) and leave
  only in a diagnostics bundle you share.
- Redesigned for iOS 27. Every screen uses system navigation bars and toolbars, inset grouped lists and forms,
  system glass, bordered and borderless buttons, segmented and inline pickers, toggles, disclosure groups,
  navigation-bar search and system sheets. Liquid Glass is kept to controls and bars, not content.
- The terminal has a native navigation bar with Disconnect, Port Forwards, Search and Actions; the extra-keys bar
  floats as a glass capsule. Session handling is unchanged.
- Onboarding steps are grouped forms that run under the status bar and footer with the system scroll edge effect.
- Icons use Dynamic Type text styles; status dots use the system pulse symbol effect.
- New App Store screenshots for iPhone 6.9-inch and iPad 13-inch, on demo data only, are in
  `marketing/app-store/screenshots/`, with `scripts/capture_asc_screenshots.sh` to regenerate them.
- No other feature or behaviour changes. Details, and the custom looks kept with their reasons, are in
  `docs/design-ios27.md`.

## 2026.12.0 (build 31)

- Moved to calendar versioning, with no app changes from 6.4.1.
