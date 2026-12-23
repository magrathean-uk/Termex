# File transfer

Termex uses SFTP with the server authentication, host trust, and routing settings from your SSH session. File transfer requires an authenticated SSH connection.

## Choose a destination

The **Files** menu beside the terminal keys has **Upload**, **Download**, **Folder** and **Queue**. **Upload** chooses local files. **Download** and **Folder** open the remote browser, and **Queue** shows the transfers.

Termex uses OSC 7 current-directory updates from the remote shell to select the upload destination. Without a directory update, it falls back to the SFTP home directory resolved by `REALPATH(".")`. Check the displayed destination before uploading.

## Browse remote files

Open a folder to browse it or a file to edit it. Row actions include download, rename, delete, and permission changes through **Mode**. The toolbar offers folder creation, upload, refresh, and selection controls.

**Edit** turns on selection for downloads, deletion, and permission changes of several items at once. A folder downloads with everything in it, on its own or as part of a selection. An item that cannot be downloaded stays selected, with the reason. Downloads of folders skip symbolic links and entries whose type is unknown.

Folder transfers do not provide the same whole-transfer SHA-256 verification or saved byte-offset resume as individual files. For a single resumable, verifiable transfer of a directory, create an archive on the source system and transfer that file.

## Shell integration

When no current-directory update is available, use **Enable Shell Integration** in the **Files** menu. Choose zsh, bash, or fish and review the remote shell configuration path. **Install on Server** appends a marked snippet once so the shell reports its directory at the prompt. This changes the selected remote configuration file.

Use **Remove from Server** in the same sheet to remove the managed block, or remove the block between `# termex-osc7-v1` and `# /termex-osc7-v1` yourself. Reconnect after changing shell startup configuration. SFTP still works without this integration; automatic targeting of the shell's current directory is unavailable.

In a tmux session, check that the displayed directory follows your shell after changing folders. If it does not, choose the destination in the remote browser instead of relying on automatic current-directory tracking.

## Existing destinations

When an upload or download would replace a file that already exists, Termex asks before the transfer starts, on top of Files, Transfers, or the terminal. **Replace This One** replaces the file, **Rename** keeps both by adding a number such as `report (1).txt`, and **Cancel** or swiping the prompt away cancels that transfer only; the rest of the queue continues. For a batch, a switch applies your choice to all remaining files.

## Resume and temporary files

Individual file transfers can retain progress after a connection interruption or a background pause. Resumption depends on the saved progress and the corresponding remote or local temporary file. Queued transfers that have not started can run from the beginning later. User-cancelled transfers do not resume.

The terminal upload picker warns for files of 50 MiB or more unless you have disabled that warning. Large transfers are more likely to be interrupted by mobile connectivity changes or app suspension.

Single-file uploads write to a hidden `.termex-tmp-...` file beside the destination and rename it into place on completion. Downloads stage a temporary file locally before replacing the destination. Interrupted transfers can leave temporary files behind. Remove a leftover only after checking that no running or resumable transfer needs it.

## Integrity results

| Result | Meaning |
| --- | --- |
| `verified` | The local and remote SHA-256 results matched. |
| `unverified` | The transfer completed without a successful remote hash comparison. |
| `integrity mismatch` | The local and remote hashes differed. Do not rely on the transferred result. |

Remote verification tries `sha256sum`, then `shasum -a 256`. Termex compares a staged file before replacing a download destination. A mismatch, cancellation, or verification connection failure leaves the existing file in place. If the server cannot supply a hash, a download keeps an existing local file, and a new file can be saved as unverified after a fresh download. An upload is moved into place and marked unverified, also when you chose to replace a file. A resumed download is restarted first when a remote hash is unavailable. Directory transfers are unverified as a whole. Overwriting an existing directory merges its contents. An upload with a detected mismatch is not renamed over the destination.

If verification fails or the result is unexpected, retain any known-good original and retry after checking the source and destination. For help, see [support](../../.github/SUPPORT.md).
