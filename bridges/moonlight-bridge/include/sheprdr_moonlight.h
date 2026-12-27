#ifndef SHEPRDR_MOONLIGHT_H
#define SHEPRDR_MOONLIGHT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SheprdrMoonlightSession SheprdrMoonlightSession;
typedef struct SheprdrMoonlightFrame SheprdrMoonlightFrame;

typedef struct {
    const char *host;
    const char *app_version;
    const char *gfe_version;
    const char *rtsp_url;
    uint32_t server_codec_modes;
    uint16_t width, height, fps;
    uint32_t bitrate;
    uint64_t generation;
    const uint8_t *key, *iv; // 16 bytes each
} SheprdrMoonlightOptions;

typedef enum {
    SHEPRDR_MOONLIGHT_CONNECTING,
    SHEPRDR_MOONLIGHT_READY,
    SHEPRDR_MOONLIGHT_STOPPED,
    SHEPRDR_MOONLIGHT_FAILED,
} SheprdrMoonlightPhase;

typedef struct {
    SheprdrMoonlightPhase phase;
    int error_code;
    uint16_t width, height;
    uint64_t frame_revision, last_damage_ns;
} SheprdrMoonlightStatus;

const char *sheprdr_moonlight_launch_parameters(void);

// Copies options and spawns an isolated helper for this stream. No connection
// state, input queue or codec instance is shared with other tiles.
SheprdrMoonlightSession *sheprdr_moonlight_start(const SheprdrMoonlightOptions *options);
// Stop accepting input and drain only queued releases. Does not wait for
// the helper. Call after releasing keys and buttons, before Stop or Destroy.
void sheprdr_moonlight_begin_stop(SheprdrMoonlightSession *session);
// Stop joins the transport worker. Call it off the AppKit thread and
// serialize it with Destroy.
void sheprdr_moonlight_stop(SheprdrMoonlightSession *session);
void sheprdr_moonlight_destroy(SheprdrMoonlightSession *session);
SheprdrMoonlightStatus sheprdr_moonlight_status(SheprdrMoonlightSession *session);

// Dequeue an owned Annex-B frame. Release it after sampling the bytes.
SheprdrMoonlightFrame *sheprdr_moonlight_take_frame(SheprdrMoonlightSession *session);
void sheprdr_moonlight_frame_free(SheprdrMoonlightFrame *frame);
const uint8_t *sheprdr_moonlight_frame_data(const SheprdrMoonlightFrame *frame);
size_t sheprdr_moonlight_frame_size(const SheprdrMoonlightFrame *frame);
uint64_t sheprdr_moonlight_frame_generation(const SheprdrMoonlightFrame *frame);
uint32_t sheprdr_moonlight_frame_sequence(const SheprdrMoonlightFrame *frame);
void sheprdr_moonlight_set_video_paused(SheprdrMoonlightSession *session, bool paused);
void sheprdr_moonlight_request_keyframe(SheprdrMoonlightSession *session);

// Disabled initially. A non-null callback enables 48 kHz stereo PCM on the
// reader thread. Samples are borrowed for the callback only. Keep context
// alive until destroy returns, even if a callback was unset during playback.
typedef void (*SheprdrMoonlightAudio)(void *context, const int16_t *samples, size_t count);
void sheprdr_moonlight_set_audio(SheprdrMoonlightSession *session, SheprdrMoonlightAudio callback, void *context);

bool sheprdr_moonlight_key(SheprdrMoonlightSession *session, uint16_t key, bool down, uint8_t modifiers);
bool sheprdr_moonlight_text(SheprdrMoonlightSession *session, const char *utf8, size_t length);
bool sheprdr_moonlight_pointer(SheprdrMoonlightSession *session, uint16_t x, uint16_t y);
bool sheprdr_moonlight_button(SheprdrMoonlightSession *session, uint8_t button, bool down);
bool sheprdr_moonlight_scroll(SheprdrMoonlightSession *session, int16_t vertical, int16_t horizontal);

#ifdef __cplusplus
}
#endif
#endif
