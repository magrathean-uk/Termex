# Changelog

Termex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept with the
release metadata, not here.

## 2027.1.1 (build 33), unreleased

- Restoring a terminal never replaces a tmux session that still has a live pane in any window. If the saved
  session has ended, Termex says so and offers to start a new one instead of starting one silently, and only a
  real reattach is reported as resumed (#57).
- The remote file editor only allows Save after the file has loaded. A failed or non-UTF-8 read shows the reason
  with Retry; a changed, missing or unknown remote version blocks the write and offers Reload, Keep a Copy or a
  confirmed Overwrite Anyway. Close and swipe ask before discarding edits (#58).
- A download or editor read that ends early is reported as a failure instead of saving a truncated file;
  resumable downloads keep their partial for Retry. Saved passwords, passphrases and key secrets are deleted
  only after the change that removes them has been saved (#47).

## 2027.1.0 (build 32), in App Review

- Anonymous usage counts (opens per day, setup size in buckets, auth mix, connection success, session length
  buckets, SFTP, tmux, port forwards and snippets used) go to Magrathean's own statistics server (Umami), with no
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
- No feature or behaviour changes. Details, and the custom looks kept with their reasons, are in
  `docs/design-ios27.md`.

## 2026.12.0 (build 31)

- Moved to calendar versioning, with no app changes from 6.4.1.
