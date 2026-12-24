# Contributing to Termex

Termex source is available under the [MIT License](../LICENSE). See the [licensing notes](../docs/legal/licensing.md) for third-party components. For contribution or licensing questions, use the existing contact at [contact@magrathean.uk](mailto:contact@magrathean.uk).

By contributing you license your contribution under this repository's MIT licence and confirm that you have the right to do so. Sign off every commit (`git commit -s`). See the [legal notice](https://github.com/magrathean-uk/.github/blob/main/LEGAL.md).

## Prepare a focused change

Work from the current checkout and preserve unrelated edits. Describe the problem, expected behavior, and affected feature. Keep changes small; avoid unrelated refactors, dependency upgrades, and generated output. Treat vendored SwiftTerm and swift-nio-ssh code as maintained local dependencies, and change it only when needed for the task.

Use the [runbook](../docs/development/runbook.md) for environment setup and executable commands. Update documentation when setup, commands, transfers, release behavior, or user-visible limitations change.

## Validate the behavior

Run the checks relevant to the change and report what they establish. Changes to transport, terminal, SFTP, known hosts, tmux, or forwarding need both SSHCore and TerminalKit tests. Use app, UI, and live-host checks where behavior crosses those boundaries. A skipped live test is not a passing live test.

If a prerequisite is missing, record its exact name and the check it blocks. Do not present source review or a successful build as device or release acceptance.

## Protect user and test data

Keep passwords, keys, tokens, fixture plists, diagnostic archives, terminal transcripts, signing material, and local environment files out of commits and public reports. Use disposable test hosts. Preserve strict concurrency, host-key validation, device-local secret storage, tmux resume, and transport-free demo behavior.

Do not add an external crash or analytics service. Keep diagnostics local. Report suspected vulnerabilities through [SECURITY.md](SECURITY.md).

## Review

Explain what changed, why, the checks run and their results, and any remaining gap. Include screenshots only when they help review a visual change and contain no private data. Confirm the diff contains no unrelated work, generated build output, or changes to third-party licence grants.
