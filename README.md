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
- Passwords, passphrases and private keys stay in Keychain-backed storage on the device. Optional iCloud sync covers servers, certificates, public key details, workplaces, snippets, startup commands and environment variables, so do not keep secrets in those.
- Free and open source, with no in-app purchases or subscription.
- Sends anonymous usage counts to Magrathean's own statistics server, with no identifier, host name, command or key.
  There is no setting for this in the app. Crash reports stay on the device unless you share them.

## Documentation

The [documentation index](docs/index.md) links the runbook, the
[file transfer guide](docs/guides/file-transfer.md), release notes and legal notices.
[Architecture](docs/architecture.md) holds the repository map and the runtime shape. The
build and test commands and the rules for contributors are in [AGENTS.md](AGENTS.md); the
workflow is in [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md) and support in
[.github/SUPPORT.md](.github/SUPPORT.md).

Getting started: open `Termex.xcodeproj` in Xcode and run the `Termex (Dev)` scheme on an
iOS simulator. The command-line build is in [AGENTS.md](AGENTS.md#build-and-test).

## Features

- Native terminal sessions with tmux attach and resume. The server needs tmux 2.2 or later.
- SFTP file transfer with a remote file browser and text editor.
- Jump hosts, port forwarding, SOCKS5 proxying and agent forwarding.
- Login with a password, an SSH key or both. Keyboard-interactive login, for example with one-time codes, is not supported yet.
- Tailnet import.
- Known-host trust: Termex asks before it trusts a new host key and refuses a changed one until you accept it.
- Face ID App Lock and system Liquid Glass controls.
- Unlimited servers, workspaces and snippets.

## Screenshots

<p>
  <img src="marketing/app-store/screenshots/iPhone17ProMax/01-ssh-terminal.png" width="200" alt="SSH terminal">
  <img src="marketing/app-store/screenshots/iPhone17ProMax/02-sftp-file-transfers.png" width="200" alt="SFTP file transfers">
  <img src="marketing/app-store/screenshots/iPhone17ProMax/03-tmux-session-resume.png" width="200" alt="tmux session resume">
</p>

More are in [marketing/app-store/screenshots](marketing/app-store/screenshots).

## Security

Report vulnerabilities privately; see [SECURITY.md](.github/SECURITY.md).

## Licence

Termex's own code is licensed under the [MIT licence](LICENSE). The App Store build also
contains Mosh, which is licensed under the GNU General Public License, version 3. The
complete corresponding source of the Mosh library in each release, including the changes
made by Blink, is available at
[https://github.com/magrathean-uk/Termex/releases/tag/mosh-source-1.4.0+blink-18.4.5](https://github.com/magrathean-uk/Termex/releases/tag/mosh-source-1.4.0+blink-18.4.5).
Third-party licences are listed in [NOTICE](NOTICE). Connect only to
systems you own or are authorised to access; see the
[terms of use](https://magrathean.uk/solutions/termex/terms/).

## Credits

Built by [Magrathean UK](https://magrathean.uk).
