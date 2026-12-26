#ifndef SHEPRDR_MOONLIGHT_IPC_H
#define SHEPRDR_MOONLIGHT_IPC_H

#include "sheprdr_moonlight.h"
#include <sys/types.h>

// Private to the app and the helper shipped in the same bundle and architecture.
enum { ML_CHANNEL_FD = 3, ML_AUDIO_FRAMES = 960, ML_AUDIO_CHANNELS = 2 };
enum {
    ML_START = 1, ML_STATUS, ML_VIDEO, ML_KEY, ML_TEXT, ML_POINTER,
    ML_BUTTON, ML_SCROLL, ML_PAUSE, ML_KEYFRAME, ML_AUDIO, ML_PCM,
};

typedef struct {
    uint32_t kind, size, value, flags;
} MlHeader;

typedef struct {
    uint64_t generation;
    uint32_t bitrate, codec_modes;
    uint16_t width, height, fps, has_gfe;
    uint8_t key[16], iv[16];
    char host[1024], version[256], gfe[256], url[8192];
} MlStart;

bool ml_pack_start(const SheprdrMoonlightOptions *options, MlStart *start);
bool ml_unpack_start(const MlStart *start, SheprdrMoonlightOptions *options);
bool ml_send(int fd, MlHeader header, const void *body);
bool ml_read_header(int fd, MlHeader *header);
bool ml_read_body(int fd, void *body, size_t size);
int ml_serve(int fd, unsigned teardown_seconds);
int ml_spawn(pid_t *pid);
void ml_reap(pid_t pid);

#endif
