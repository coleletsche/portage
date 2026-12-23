// SPDX-License-Identifier: GPL-2.0-or-later
#include "Bridge.h"
#include <fcntl.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

union Control {
    struct cmsghdr align;
    char bytes[CMSG_SPACE(sizeof(int))];
};

int receive_disk(int socket_fd, const char *device) {
    union Control control = {0};
    // authopen sends the descriptor as ancillary data. The accompanying
    // status bytes are not the disk contents and may span more than one byte.
    char status[64];
    struct iovec io = { status, sizeof status };
    struct msghdr msg = { .msg_iov = &io, .msg_iovlen = 1,
        .msg_control = control.bytes, .msg_controllen = sizeof control.bytes };
    if (recvmsg(socket_fd, &msg, MSG_DONTWAIT) < 0) return -1;
    struct cmsghdr *header = CMSG_FIRSTHDR(&msg);
    if ((msg.msg_flags & MSG_CTRUNC) || !header || header->cmsg_type != SCM_RIGHTS || header->cmsg_level != SOL_SOCKET ||
        header->cmsg_len != CMSG_LEN(sizeof(int))) return -1;
    int fd;
    memcpy(&fd, CMSG_DATA(header), sizeof fd);
    struct stat expected, actual;
    if (lstat(device, &expected) || !S_ISBLK(expected.st_mode) ||
        fstat(fd, &actual) || !S_ISBLK(actual.st_mode)
        || actual.st_rdev != expected.st_rdev ||
        (fcntl(fd, F_GETFL) & O_ACCMODE) != O_RDWR || fcntl(fd, F_SETFD, FD_CLOEXEC)) {
        close(fd);
        return -1;
    }
    return fd;
}
