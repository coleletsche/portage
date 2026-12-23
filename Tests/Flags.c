// SPDX-License-Identifier: GPL-2.0-or-later
// Run only on a freshly formatted, ordinary test image. Never a device.
#include "config.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "attrib.h"
#include "volume.h"

int main(int argc, char **argv) {
    struct stat st;
    if (argc != 2 || lstat(argv[1], &st) || !S_ISREG(st.st_mode)) return 1;
    ntfs_volume *vol = ntfs_mount(argv[1], 0);
    if (!vol || vol->flags != 0) return 1;
    if (ntfs_volume_write_flags(vol, const_cpu_to_le16(0x0080))) return 1;
    return ntfs_umount(vol, FALSE) != 0;
}
