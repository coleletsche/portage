<p align="center">
  <img src="Docs/Images/portage.png" width="96" alt="">
</p>
<h1 align="center">Portage</h1>
<p align="center"><strong>Copy files from your Mac to NTFS with automatic read-back verification.</strong></p>
<p align="center">macOS 15+ &nbsp; · &nbsp; SwiftUI &nbsp; · &nbsp; <a href="LICENSE">GPL-2.0-or-later</a></p>
<p align="center">
  <a href="#build-and-run">Build and run</a> &nbsp; · &nbsp;
  <a href="#your-first-transfer">First transfer</a> &nbsp; · &nbsp;
  <a href="#troubleshooting">Troubleshooting</a> &nbsp; · &nbsp;
  <a href="Docs/Development.md">Under the hood</a>
</p>

<p align="center">
  <img src="Docs/Images/destination.png" width="48%" alt="Portage in light mode with three items ready to copy directly into Photos › Trips">
  <img src="Docs/Images/progress.png" width="48%" alt="Portage in dark mode showing 32.78% progress, copied bytes, write speed and estimated time left">
</p>

Portage is a small Mac app for occasional transfers to external Windows drives. Drop in files or folders, choose a destination and let Portage copy and verify them. Your originals stay on your Mac. No kernel extension, background service or FUSE installation is required.

> [!WARNING]
> **Experimental filesystem writer.** Back up the destination before use. Start with a spare drive and files you can replace. An interrupted write or software fault can damage the filesystem, including existing data.

## Build and run

Use a Mac running macOS 15 or later with Xcode installed. Portage has been tested on Apple silicon. The repository includes the NTFS-3G source archive, so the build runs offline after cloning.

```sh
git clone https://github.com/coleletsche/portage.git
cd portage
make
open Portage.app
```

The build produces a locally signed app in the project folder. Write access is limited to transfers you start in Portage. Finder keeps its usual read-only access.

## Your first transfer

1. Connect a clean, unencrypted NTFS 3.x external drive. Close any files open on it.
2. Drop files or folders into Portage, or press **⌘O**. Check the drive name and use **Browse…** (**⌘B**) to pick a folder. **Top level** means the root of the drive.
3. Choose a copy mode. Portage remembers your choice.

   | Mode | Where a selected file goes |
   | --- | --- |
   | **Copy directly** · default | `Photos/Trips/beach.jpg` |
   | **New folder** · enter “Summer” | `Photos/Trips/Summer/beach.jpg` |

4. Click **Copy to Drive** as soon as you’re ready. If Portage is still counting files, **Preparing transfer…** appears until the scan finishes. Review the size and destination, then confirm. Allow removable-volume access and authorize macOS’s `authopen` utility if prompted. The drive briefly disappears from Finder. Keep it connected.
5. Wait for **Copy complete**. Use **Show in Finder** to inspect the result or **⌘N** to start another transfer. Eject the drive in Finder before disconnecting.

### Reading the transfer screen

The ring tracks copying and verification together. **Copied** counts file contents once, so it reaches the total when the ring is halfway around. **Write speed** changes to **Read speed** when Portage verifies the files.

**Time left** estimates both passes. Portage initially uses the recent write speed to estimate verification time, then switches to measured read speed. The estimate can change as the drive speeds up or slows down.

### Symbolic links

Portage skips symbolic links without following their targets. If your selection contains links, review their paths in the confirmation dialog and choose **Skip Links & Copy** or **Cancel**. A selection made entirely of links leaves the drive untouched.

Select **Remember my choice** to skip links automatically on future transfers. You’ll still confirm the destination. To restore the link prompt, click **?** and turn off **Skip symbolic links without asking**.

After a transfer, click **View list** next to the skipped count to see the full source paths. Only the preference is saved. A copied Python `.venv` may be incomplete, so recreate it from your project’s dependencies before use.

### What gets checked

- **Before writing** Portage checks the volume, available space, destination path and incoming names. A name conflict stops the batch. Portage never merges folders or overwrites existing files.
- **During verification** Portage reopens NTFS read-only and compares each file’s SHA-256 digest with the data copied from your Mac. Progress includes both passes. Read-back verification cannot guarantee durability after a hardware failure.
- **What transfers** File contents and folder structure, including empty folders and hidden files. Symbolic links are skipped. Other special files still block the transfer. Mac tags, permissions, dates, extended attributes and resource forks are omitted. New files use permissive NTFS permissions.

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| Drive missing | Check that Finder mounted the drive, then refresh Portage. The picker excludes internal disks, disk images and write-protected media. |
| Volume marked dirty | Back up readable files. Check the drive in Windows with [CHKDSK](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/chkdsk) and safely eject it before retrying. Portage refuses to bypass this flag. |
| Access denied | Check **System Settings → Privacy & Security → Files & Folders → Portage** for removable-volume access. |
| Drive in use | Close files and apps using the drive. Portage will never force an unmount. |
| Transfer interrupted | Keep your originals. Partial files may remain. If the drive fails to remount or reports errors, check it in Windows before retrying. |

## Development

Run `make test` to exercise copying, verification and failure cases on disposable NTFS images. No external drive is needed. See [development notes](Docs/Development.md) for the write sequence, dependency checksum and optional mounted-image tests.

For bug reports, include the macOS version, Portage version, copy mode and exact error. Remove personal filenames, drive labels and identifiers from screenshots and logs.

## License

Portage is licensed under [GPL-2.0-or-later](LICENSE). The [bundled NTFS-3G source](vendor/ntfs-3g.tgz) retains its upstream copyright notices and per-file licenses. The build applies a [local patch](vendor/ntfs-3g-short-names.patch) to preserve the Windows short-name setting.
