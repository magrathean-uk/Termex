# File Transfer

Termex file transfer uses SFTP over the same trusted SSH connection as the terminal.

## Terminal Buttons

Use `+` to upload a local file to the connected server. Use `↓` or **Remote Files** to open the remote file browser. SFTP requires Termex Pro and an authenticated SSH connection.

Termex chooses the remote folder from OSC 7 cwd updates emitted by your shell. If no cwd has arrived yet, Termex falls back to the SFTP home directory from `REALPATH(".")` and shows that fallback before starting the upload.

## Remote File Browser

Open a folder to browse it, or open a file in the editor. Row actions support download, rename, delete, and permission changes through **Mode**. The toolbar supports creating folders, uploading files, and refreshing the listing. Use selection mode for bulk file downloads, deletion, and permission changes; directory downloads are skipped.

## Shell Integration

Install shell integration per server from the transfer or server settings flow. Termex appends an idempotent snippet to the selected remote shell rc file so the shell emits OSC 7 when the current directory changes.

Uninstall by removing the Termex-marked block from that rc file, then reconnect. The SFTP transfer path still works without shell integration; only automatic cwd targeting is lost.

If you use tmux, set `set-option -g allow-passthrough on` so OSC 7 cwd updates propagate from your shell through tmux to Termex.

## Resume

Transfers keep resumable progress when the connection drops after bytes have moved or when the app pauses an active transfer in the background. Termex resumes from the saved offset when network is available and the server-side temporary file or local temporary file still matches the saved progress.

Queued transfers that have not started can run from the beginning later. User-canceled transfers do not resume.

Termex warns before files over 50 MiB because those transfers are more likely to be interrupted on mobile networks or during app suspension.

## Temporary Files

Uploads write to a hidden `.termex-tmp-...` file next to the destination, then rename it into place after the upload succeeds. Downloads use the same `.termex-tmp-...` pattern locally before replacing the final file.

If a transfer is canceled or the connection drops at the wrong moment, a `.termex-tmp-...` file can be left behind. Remove it by hand once you confirm no transfer is still running.

## Integrity

`verified` means the transferred bytes matched the expected SHA-256 check.

`unverified` means Termex could not complete the SHA-256 check, usually because the server lacks `sha256sum` or the verifier command failed. The transfer may still have completed, but Termex cannot prove it.

`integrity mismatch` means the SHA-256 result did not match. Treat the file as unsafe, delete it, and retry.

## Out Of Scope

Directory transfer is not built in. Use `tar` as a workaround, then upload or download the archive.

The remote browser can manage folders, but it does not recursively upload or download their contents.
