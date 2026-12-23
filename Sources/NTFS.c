// SPDX-License-Identifier: GPL-2.0-or-later
#include "Bridge.h"
#include "config.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include "attrib.h"
#include "volume.h"
#include "device.h"
#include "dir.h"
#include "cache.h"
#include <fcntl.h>
#include "unistr.h"
#include "ntfstime.h"

struct TransferVolume {
    ntfs_volume *disk;
    struct ntfs_device_operations ops;
    int fd;
    ntfs_inode *parent, *item;
    ntfs_attr *data;
    int64_t offset;
    int writing;
};

static int fail(int code) {
    errno = code ? code : EIO;
    return -1;
}

// Keep one open descriptor throughout preflight, writing and read-back.
// Use NTFS-3G's Unix I/O operations with a borrowed int* as d_private.
static int borrow_disk(struct ntfs_device *dev, int flags) {
    struct stat st;
    int fd = *(int *)dev->d_private;
    if (fstat(fd, &st)) return -1;
    if (S_ISBLK(st.st_mode)) NDevSetBlock(dev);
    if ((flags & O_ACCMODE) == O_RDONLY) NDevSetReadOnly(dev);
    NDevSetOpen(dev);
    return 0;
}

static int release_disk(struct ntfs_device *dev) {
    NDevClearOpen(dev);
    return 0; // ntfs_umount calls the Unix sync operation before close.
}

TransferVolume *volume_open(int fd, int writing) {
    const int access = fcntl(fd, F_GETFL);
    if (access < 0) return NULL;
    const int read_only = (access & O_ACCMODE) == O_RDONLY;
    if (writing && read_only) { errno = EROFS; return NULL; }
    struct flock lock = { .l_type = read_only ? F_RDLCK : F_WRLCK, .l_whence = SEEK_SET };
    if (fcntl(fd, F_SETLK, &lock)) return NULL;
    ntfs_set_char_encoding("UTF-8");
    TransferVolume *v = calloc(1, sizeof *v);
    if (!v) return NULL;
    v->writing = writing;
    v->fd = fd;
    v->ops = ntfs_device_default_io_ops;
    v->ops.open = borrow_disk;
    v->ops.close = release_disk;
    struct ntfs_device *dev = ntfs_device_alloc("NTFS", 0, &v->ops, &v->fd);
    // No recovery, no ignoring hibernation and no read-only fallback.
    if (dev) v->disk = ntfs_device_mount(dev, writing ? 0 : NTFS_MNT_RDONLY);
    if (v->disk) ntfs_create_lru_caches(v->disk);
    if (!v->disk || (writing && NVolReadOnly(v->disk)) || ntfs_set_ignore_case(v->disk)) {
        int error = errno;
        if (v->disk) ntfs_umount(v->disk, FALSE);
        else if (dev) ntfs_device_free(dev);
        free(v);
        fail(error);
        return NULL;
    }
    NVolClearCompression(v->disk);
    return v;
}

static int unused_name(ntfs_inode *dir, const char *name, ntfschar **unicode) {
    int length = ntfs_mbstoucs(name, unicode);
    if (length <= 0 || length > 255 || ntfs_forbidden_names(dir->vol, *unicode, length, TRUE))
        return fail(EINVAL);
    errno = 0;
    if (ntfs_inode_lookup_by_name(dir, *unicode, length) != (u64)-1)
        return fail(EEXIST);
    return errno == ENOENT ? length : fail(errno);
}

// Windows can disable generation of 8.3 names on an otherwise clean disk.
// Accept only this setting. Reject every other nonzero flag during preflight.
#define SHORT_NAMES_DISABLED const_cpu_to_le16(0x0080)

uint16_t volume_flags(const TransferVolume *v) {
    return le16_to_cpu(v->disk->flags);
}

// Recheck every existing component with the device locked. Do not cross
// junctions or follow a missing folder back to the root.
static ntfs_inode *destination_directory(ntfs_volume *vol, const char *path) {
    if (!path || *path != '/') { errno = ENOTDIR; return NULL; }
    ntfs_inode *dir = ntfs_inode_open(vol, FILE_root);
    if (!dir || !path[1]) return dir;
    char *copy = strdup(path + 1);
    char *cursor = copy;
    int error = ENOMEM;
    while (cursor) {
        const char *name = strsep(&cursor, "/");
        if (!*name || !strcmp(name, ".") || !strcmp(name, "..")) {
            error = ENOTDIR;
            break;
        }
        ntfs_inode *next = ntfs_pathname_to_inode(vol, dir, name);
        if (!next) { error = errno ?: ENOENT; break; }
        if (ntfs_inode_close(dir)) {
            error = errno ?: EIO;
            dir = next;
            break;
        }
        dir = next;
        if (!(dir->mrec->flags & MFT_RECORD_IS_DIRECTORY)) { error = ENOTDIR; break; }
        if (dir->mft_no < FILE_first_user ||
            (dir->flags & (FILE_ATTR_REPARSE_POINT | FILE_ATTR_ENCRYPTED))) {
            error = EACCES;
            break;
        }
        if (!cursor) { free(copy); return dir; }
    }
    free(copy);
    ntfs_inode_close(dir);
    errno = error;
    return NULL;
}

int volume_check(TransferVolume *v, const char *parent, int64_t bytes, int64_t items) {
    if (v->writing || v->parent) return fail(EINVAL);
    ntfs_volume *vol = v->disk;
    if (vol->flags & ~SHORT_NAMES_DISABLED) return fail(EBUSY);
    if (vol->major_ver != 3) return fail(ENOTSUP);
    if (ntfs_volume_check_hiberfile(vol, 0)) return fail(EPERM);
    if (ntfs_volume_get_free_space(vol)) return -1;
    // Include rounding per file, MFT records, directory indices and a reserve.
    int64_t free_bytes = vol->free_clusters * (int64_t)vol->cluster_size;
    if (free_bytes - bytes < items * (vol->cluster_size + 4096LL) + (4LL << 20))
        return fail(ENOSPC);
    // Keep this directory open for the whole batch. volume_close releases it.
    v->parent = destination_directory(vol, parent);
    return v->parent ? 0 : -1;
}

int volume_check_name(TransferVolume *v, const char *name) {
    if (v->writing || !v->parent) return fail(EINVAL);
    ntfschar *unicode = NULL;
    int length = unused_name(v->parent, name, &unicode);
    int error = errno;
    free(unicode);
    return length > 0 ? 0 : fail(error);
}

// Only toggle our own dirty bit on a volume which passed the clean preflight.
int volume_mark(TransferVolume *v, int dirty) {
    const le16 settings = v->disk->flags & SHORT_NAMES_DISABLED;
    if (!v->writing || v->disk->flags != (settings | (dirty ? 0 : VOLUME_IS_DIRTY)))
        return fail(EPERM);
    const le16 desired = settings | (dirty ? VOLUME_IS_DIRTY : 0);
    if (ntfs_volume_write_flags(v->disk, desired)) return -1;
    if (v->disk->flags != desired) return fail(EIO);
    return ntfs_device_sync(v->disk->dev);
}

int item_close(TransferVolume *v) {
    int error = 0;
    if (v->data) ntfs_attr_close(v->data);
    if (v->item) {
        if (v->writing) {
            ntfs_inode_update_times(v->item, NTFS_UPDATE_MCTIME);
            if (ntfs_inode_close_in_dir(v->item, v->parent)) error = errno ?: EIO;
        } else if (ntfs_inode_close(v->item)) error = errno ?: EIO;
    }
    if (v->parent) {
        if (v->writing) ntfs_inode_update_times(v->parent, NTFS_UPDATE_MCTIME);
        if (ntfs_inode_close(v->parent)) error = errno ?: EIO;
    }
    v->data = NULL;
    v->parent = v->item = NULL;
    return error ? fail(error) : 0;
}

int item_open(TransferVolume *v, const char *parent, const char *name, int directory, int64_t size) {
    v->offset = 0;
    v->parent = ntfs_pathname_to_inode(v->disk, NULL, parent);
    if (!v->parent) return -1;
    if (v->writing) {
        ntfschar *unicode = NULL;
        int length = unused_name(v->parent, name, &unicode);
        if (length > 0)
            v->item = ntfs_create(v->parent, 0, unicode, length, directory ? S_IFDIR : S_IFREG);
        free(unicode);
    } else {
        v->item = ntfs_pathname_to_inode(v->disk, v->parent, name);
    }
    if (!v->item) return -1;
    if (!!(v->item->mrec->flags & MFT_RECORD_IS_DIRECTORY) != !!directory) return fail(EIO);
    if (directory) return 0;
    v->data = ntfs_attr_open(v->item, AT_DATA, AT_UNNAMED, 0);
    if (!v->data) return -1;
    if (!v->writing && v->data->data_size != size) return fail(EIO);
    return 0;
}

int item_io(TransferVolume *v, void *buffer, int count) {
    while (count > 0) {
        s64 n = v->writing ? ntfs_attr_pwrite(v->data, v->offset, count, buffer)
                           : ntfs_attr_pread(v->data, v->offset, count, buffer);
        if (n <= 0) return fail(n ? errno : EIO);
        count -= n;
        v->offset += n;
        buffer = (char *)buffer + n;
    }
    return 0;
}

int volume_close(TransferVolume *v) {
    int error = item_close(v) ? errno : 0;
    if (ntfs_umount(v->disk, FALSE)) error = errno ?: EIO;
    free(v);
    return error ? fail(error) : 0;
}
