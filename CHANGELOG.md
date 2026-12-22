# Changelog

Termex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept with the
release metadata, not here.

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
  `marketing/app-store/2027.1.0/screenshots/`, with `scripts/capture_asc_screenshots.sh` to regenerate them.
- No other feature or behaviour changes. Details, and the custom looks kept with their reasons, are in
  `docs/design-ios27.md`.

## 2026.12.0 (build 31)

- Moved to calendar versioning, with no app changes from 6.4.1.
