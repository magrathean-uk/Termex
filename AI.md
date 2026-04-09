# AI.md

Use this repository's docs as the source of truth.

## Read first

- [README](./README.md)
- [Features](./FEATURES.md)
- [How it works](./HOW_IT_WORKS.md)
- [Release notes](./RELEASE_NOTES.md)

## Guardrails

- Keep sensitive values in Keychain-backed storage.
- Use `~/dev/creds/AuthKey_96SRQR4URV.p8` for App Store Connect signing when needed; that key is shared with Nodex and Teslatlas.
- Use `~/dev/creds/git.key` for local GitHub auth notes instead of repo-local paths.
- Preserve strict concurrency and SSH trust handling.
- Avoid changing vendored package output unless the package source itself changes.
