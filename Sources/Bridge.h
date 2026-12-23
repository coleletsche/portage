#pragma once
#include <stdint.h>

typedef struct TransferVolume TransferVolume;
TransferVolume *volume_open(int fd, int writing);
uint16_t volume_flags(const TransferVolume *v);
int volume_check(TransferVolume *v, const char *parent, int64_t bytes, int64_t items);
int volume_check_name(TransferVolume *v, const char *name);
int volume_mark(TransferVolume *v, int dirty);
int volume_close(TransferVolume *v);
int item_open(TransferVolume *v, const char *parent, const char *name, int directory, int64_t size);
int item_io(TransferVolume *v, void *buffer, int count);
int item_close(TransferVolume *v);

int receive_disk(int socket_fd, const char *device);
