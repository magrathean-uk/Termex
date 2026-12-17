# Changelog

Termex uses calendar versions from 2026.12.0. App Store "What's New" copy is approved separately and kept with the
release metadata, not here.

## 2027.1.0 (build 32), unreleased

- Anonymous usage counts (opens per day, setup size in buckets, auth mix, connection success, session length
  buckets, SFTP, tmux, port forwards and snippets used) go to Magrathean's own statistics server (Umami), with no
  user, install or device identifier, no IP address and never hostnames, commands or keys. Settings > Share
  anonymous usage data, on by default, turns it off and deletes anything not yet sent; a remote switch can stop
  all uploads. Crash reports stay on the device (MetricKit) and leave only in a diagnostics bundle you share.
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
