# Portage

A small, self-contained Mac app for copying files to an external NTFS drive. The included build targets Apple silicon and macOS 15 or newer. It is locally signed for development. It installs no kernel extensions, background services or Homebrew packages.

## First transfer

1. Back up the drive. Start with a spare NTFS drive and a few files you can replace. The app writes directly to NTFS. Automated write tests use disposable images.
2. Connect the drive and wait for it to appear in Finder. Close any files open on that volume.
3. Open **Portage.app**. Drop files and folders onto the window or click **Choose Files…**.
4. Check the drive under **Destination**. Click **Browse…** (⌘B) to choose an existing folder on the drive, or leave **Save in** at **Top level**. The reset arrow returns to the top level. Changing drives resets the location.
5. Choose a copy mode. Portage starts with **Copy directly** and remembers your last choice.
   - **Copy directly** places the selected files and folders in **Save in**. For example, copying `beach.jpg` to `Photos › Trips` creates `Photos/Trips/beach.jpg`. Selected folders keep their names and contents.
   - **New folder** groups the selection in a new subfolder. Entering `Florida 2005` in **Name** creates `Photos/Trips/Florida 2005/beach.jpg`.
6. Click **Copy to Drive**, confirm the destination, and allow Portage to access removable volumes if prompted. macOS may also ask you to authorize its built-in authopen utility for the selected volume. The volume disappears from Finder temporarily. Keep it connected until the app finishes.
7. The percentage includes both copying and verification. Use **Show in Finder** to reveal the copied items or new folder or **New Transfer** (⌘N) to copy more files. Eject the drive in Finder before unplugging it. Keep the originals until you’ve checked the files on the receiving computer.

Portage provides write access through its own copy window. Finder returns to read-only access after each transfer. Copying and verifying both take time, especially with large files.

## Limits and recovery

- Use trusted, clean, unencrypted NTFS 3.x volumes. Internal disks, disk images, read-only media and unmounted volumes are excluded from the app’s picker. A write-protected or locked drive may be absent. Use the refresh button after reconnecting.
- Portage copies ordinary file contents and folder structure, including hidden files and empty directories. It does not preserve Mac metadata, permissions, dates, resource forks or extended attributes. New files use NTFS-3G’s permissive default security descriptor. Do not rely on the source permissions for privacy.
- Portage never merges folders or overwrites files. If an incoming name already exists, even with different capitalization, the entire batch stops before writing. Remove the conflicting item from the queue, rename it on your Mac or choose another destination.
- Links, special files, duplicate names and Windows-incompatible names can stop a transfer. Download cloud-only files locally first. Avoid editing source files while copying.
- If access is denied or cancelled after unmounting, Portage attempts to remount the volume. Check **System Settings → Privacy & Security → Files & Folders → Portage** for removable-volume access. If unmounting fails, close files and apps using the drive and retry. There is no forced unmount.
- If a copy fails, keep the originals. Partial files may remain in the destination. A failed write or loss of power can damage the filesystem. If the volume is dirty, hibernated or no longer mounts, check it in Windows, fully shut down Windows and safely eject the drive before trying again. Portage does not force journal recovery, format disks or remove hibernation files.

## Implementation

The SwiftUI app enumerates external physical disks using diskutil and matches the selected volume against its I/O Registry ID before writing. It unmounts one volume and keeps a single open block device descriptor throughout. If direct access requires authorization, Portage launches the [macOS authopen utility](https://keith.github.io/xcode-man-pages/authopen.1.html) as a direct child. It requests read/write access to just the selected device without creating or truncating anything. Portage receives the descriptor over a private socket pair, verifies the device number and access mode, and rechecks the volume identity before writing. The app does not collect or save passwords.

Portage validates the selected path while mounted, then checks the existing directories again from NTFS metadata. Missing parents, links, junctions, encrypted directories and protected system paths are rejected. The bundled NTFS-3G library checks the volume, free space and destination. Portage checks the dirty bit before opening for writes, marks the write in progress, flushes and closes the filesystem, then clears its own marker after a successful close. It reopens the volume through the library in read-only mode, checks every item, and compares SHA-256 digests of file contents. Verification checks what the filesystem reads back, including any operating system or device caches. It cannot guarantee durability after a hardware failure. The descriptor closes before diskutil remounts the volume read-only.

## Build and tests

Run `make` in this directory with Xcode installed to produce `Portage.app`. The build uses the pinned [NTFS-3G 2026.12.17 source release](https://github.com/tuxera/ntfs-3g/releases/tag/2026.12.17) in `vendor/ntfs-3g.tgz` and checks its published SHA-256. The build applies `vendor/ntfs-3g-short-names.patch` before linking the library statically. This preserves the Windows short-name setting (0x0080) when Portage toggles its dirty marker. Other nonzero flags still block writing. No FUSE installation or network download is required.

Run `make test` for disposable image tests using both 512-byte and 4096-byte sectors, each with and without the short-name flag. The tests reopen the volume to check that dirty-marker updates and file transfers preserve the flag. They compare whole-image hashes before and after rejected batches, including a conflict on the last item. They exercise direct copies at the top level and in existing folders, multi-chunk copies, nested and empty folders, Unicode, zero-length files, directory index growth, changed inputs, duplicates, insufficient space and dirty volumes. The tests also read the output with ntfscat and run ntfsfix in no-action mode.

The optional `make device-test DEVICE=diskN MOUNT="/Volumes/Test"` is for a disposable, mounted, writable NTFS disk image only. Substitute its actual device identifier and mount point. The test build rejects physical disks. It copies an archive into a new folder, then selects that folder and makes a second, nested transfer. It checks that a duplicate is rejected before unmounting, copies a file directly into the existing folder and reads back both files through macOS. The test exercises authopen by default. Add `DIRECT=1` for an image already accessible to your account. The test never writes to physical disks.

## License

Portage is available under GPL-2.0-or-later. See LICENSE. NTFS-3G retains the upstream authors’ copyrights and per-file licenses. Its source archive, license texts and build instructions are included in this project.
