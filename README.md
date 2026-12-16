<p align="center">
  <img src=".github/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Termex</h1>

<p align="center">SSH client for iPhone and iPad that keeps terminal sessions alive through tmux.</p>

<p align="center">
  <a href="https://magrathean.uk/solutions/termex/">Website</a> ·
  <a href="https://github.com/magrathean-uk/Termex/tree/main/docs">Documentation</a> ·
  <a href="https://apps.apple.com/app/id6759266993">App Store</a> ·
  <a href="https://magrathean.uk/solutions/termex/privacy/">Privacy</a>
</p>

- Native **iOS** app in Swift and SwiftUI, with a local package for SSH, terminal and configuration code.
- Sessions run in **tmux** on the server, so they survive a disconnect or an app relaunch.
- Secrets stay in Keychain-backed storage; an optional Apple/iCloud mode syncs non-secret metadata.
- Free and open source, with no in-app purchases or subscription.

## Documentation

The [documentation index](docs/index.md) links the runbook, the
[file transfer guide](docs/guides/file-transfer.md), release notes and legal notices.
[Architecture and local builds](docs/architecture.md) holds the repository map, runtime
shape and the build command. Rules for contributors are in [AGENTS.md](AGENTS.md); the
workflow is in [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) and support in
[.github/SUPPORT.md](.github/SUPPORT.md).

Getting started: open `Termex.xcodeproj` in Xcode and run the `Termex (Dev)` scheme on an
iOS simulator. The full command-line build is in the runbook.

## Features

- Native terminal sessions with tmux attach and resume.
- Native SFTP file transfer.
- Jump hosts, port forwarding, SOCKS5 proxying and agent forwarding.
- Tailnet import.
- Known-host trust with explicit prompts for unknown or changed keys.
- Liquid Glass terminal sheets and Face ID App Lock on iOS 27.
- Unlimited servers, workspaces and snippets.

## Screenshots

<p>
  <img src="marketing/app-store/v4.0.0/iPhone17ProMax/01-ssh-terminal.png" width="200" alt="SSH terminal">
  <img src="marketing/app-store/v4.0.0/iPhone17ProMax/02-sftp-file-transfers.png" width="200" alt="SFTP file transfers">
  <img src="marketing/app-store/v4.0.0/iPhone17ProMax/03-tmux-session-resume.png" width="200" alt="tmux session resume">
</p>

More are in [marketing/app-store](marketing/app-store).

## Security

Report vulnerabilities privately; see [SECURITY.md](.github/SECURITY.md).

## Licence

[MIT](LICENSE). Third-party licences are listed in [NOTICE](NOTICE). Connect only to
systems you own or are authorised to access; see the
[terms of use](https://magrathean.uk/solutions/termex/terms/).

## Credits

Built by [Magrathean UK](https://magrathean.uk).
