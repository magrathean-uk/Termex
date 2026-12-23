# File transfer

Termex uses SFTP with the server authentication, host trust, and routing settings from your SSH session. File transfer requires an authenticated SSH connection.

## Choose a destination

The **Files** menu beside the terminal keys has **Browse Files**, **Upload** and **Transfers**. **Browse Files** opens the remote browser, where you also download. **Upload** chooses local files, and **Transfers** shows the queue.

Before an upload from the terminal starts, Termex shows the files, the server and the destination folder. In a persistent tmux session it asks tmux for the folder of the current pane. Otherwise it uses the OSC 7 current-directory updates of the remote shell, and the home folder if the shell has never sent one. When Termex cannot be sure of the folder, it asks you to check or enter it.

## Browse remote files

Open a folder to browse it or a file to edit it. Row actions include download, **Info** with the full path, rename, delete, and permission changes through **Mode**. A file that cannot be edited offers **Download** instead. The toolbar offers folder creation, upload, refresh, and selection controls.

**Edit** turns on selection for downloads, deletion, and permission changes of several items at once. A folder downloads with everything in it, on its own or as part of a selection. An item that cannot be downloaded stays selected, with the reason. Folder transfers skip symbolic links, entries whose type is unknown and names that cannot be used on this device. An item that cannot be read or written does not stop the others. The row in **Transfers** then says **Incomplete** and names what is missing. If nothing could be copied, the transfer fails. The size of a folder is not known before the end of its download, so the row shows the amount that has arrived instead of a percentage.

When Termex goes to the background, it keeps unsaved text of the editor on this device. Open the file again to restore or discard it. The text can be read only while the device is unlocked, is not part of backups, and is removed when you save or discard it, or after seven days.

Folder transfers do not provide the same whole-transfer SHA-256 verification or saved byte-offset resume as individual files. For a single resumable, verifiable transfer of a directory, create an archive on the source system and transfer that file.

## Shell integration

When no current-directory update is available, use **Enable Shell Integration** in the **Files** menu. Once it works, the entry is called **Shell Integration**. Choose zsh, bash, or fish and review the remote shell configuration path. **Install on Server** appends a marked snippet once so the shell reports its directory at the prompt. This changes the selected remote configuration file.

Use **Remove from Server** in the same sheet to remove the managed block, or remove the block between `# termex-osc7-v1` and `# /termex-osc7-v1` yourself. Reconnect after changing shell startup configuration. SFTP still works without this integration; automatic targeting of the shell's current directory is unavailable.

A persistent tmux session of Termex does not need this integration for uploads, because Termex asks tmux for the folder. If you start tmux yourself, check the destination that Termex shows before the upload.

## Find your downloads

Downloads are saved in the **Downloads** folder of Termex. Open the Files app and go to **On My iPhone** or **On My iPad**, then **Termex**, then **Downloads**. You can move, share or delete the files there. Unfinished downloads do not appear in that folder. Files from earlier versions stay where they were saved, and their rows in **Transfers** still open them.

A finished download in **Transfers** also has buttons for Quick Look, Share, Save to Files and Delete. A folder has all of them except Quick Look.

## Existing destinations

When an upload or download would replace a file that already exists, Termex asks before the transfer starts, on top of Files, Transfers, or the terminal. **Replace This One** replaces the file, **Rename** keeps both by adding a number such as `report (1).txt`, and **Skip** or swiping the prompt away cancels that transfer only; the rest of the queue continues. If the name is taken while a download is running, the finished file is saved under the next free name. If you change the address or user name of a server, its waiting transfers stop, and **Retry** sends them to the new one. For a batch, a switch applies your choice to all remaining files.

## Resume and temporary files

Individual file transfers can retain progress after a connection interruption or a background pause. Resumption depends on the saved progress and the corresponding remote or local temporary file. Queued transfers that have not started can run from the beginning later. User-cancelled transfers do not resume.

The terminal upload picker warns for files of 50 MiB or more unless you have disabled that warning. Large transfers are more likely to be interrupted by mobile connectivity changes or app suspension.

Single-file uploads write to a hidden `.termex-tmp-...` file beside the destination and rename it into place on completion. Termex removes the hidden file of a cancelled or failed upload. If the server cannot be reached, it tries again the next time you connect. Downloads stage a temporary file inside the app before it moves to **Downloads**. A paused folder download keeps the files that have arrived and continues by itself.

## Integrity results

| Result | Meaning |
| --- | --- |
| `Verified` | The local and remote SHA-256 results matched. |
| `Unverified` | The transfer completed without a successful remote hash comparison. |
| `Failed` | The local and remote hashes differed, and the row says that the copy does not match. The copy was not kept. |

Remote verification tries `sha256sum`, then `shasum -a 256`. If a file such as a live log has only grown since the download started, Termex compares the part that it downloaded. If it changed in another way, the row says so and you can try again. Termex compares a staged file before replacing a download destination. A mismatch, cancellation, or verification connection failure leaves the existing file in place. If the server cannot supply a hash, an existing local file is kept and the new one is saved beside it as unverified. An upload is moved into place and marked unverified, also when you chose to replace a file. A resumed download is then also kept as unverified; Termex continues it only while the size and modification time of the remote file are unchanged. Directory transfers are unverified as a whole. Overwriting an existing directory merges its contents. An upload with a detected mismatch is not renamed over the destination.

If verification fails or the result is unexpected, retain any known-good original and retry after checking the source and destination. For help, see [support](../../.github/SUPPORT.md).
