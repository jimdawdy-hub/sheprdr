#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include "sheprdr_moonlight.h"

#include <Limelight.h>
#include <errno.h>
#include <openssl/crypto.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum {
    frames_capacity = 24,
    max_frame_bytes = 8 * 1024 * 1024,
    max_queue_bytes = 16 * 1024 * 1024,
};

struct SheprdrMoonlightFrame {
    uint64_t generation;
    size_t length;
    uint32_t sequence;
    uint8_t bytes[];
};

struct SheprdrMoonlightSession {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    pthread_t worker;
    bool worker_created, stopping, finished, terminated, needs_keyframe, video_paused;
    bool reports_latency;
    uint64_t generation;
    SERVER_INFORMATION server;
    STREAM_CONFIGURATION config;
    SheprdrMoonlightStatus status;
    SheprdrMoonlightFrame *frames[frames_capacity];
    size_t next, frames_count, queued_bytes;
};

// moonlight-common-c keeps its stream in process globals. LiStopConnection
// joins video workers, but the context-free AsyncTerm callback is detached.
static _Atomic(SheprdrMoonlightSession *) active_stream;
static pthread_mutex_t termination_lock = PTHREAD_MUTEX_INITIALIZER;

// Never hold stream->lock here. AsyncTerm takes termination_lock first and
// may still be waiting for stream->lock after loading the active pointer.
static void retire_stream(void) {
    pthread_mutex_lock(&termination_lock);
    atomic_store(&active_stream, NULL);
    pthread_mutex_unlock(&termination_lock);
}

const char *sheprdr_moonlight_launch_parameters(void) {
    return LiGetLaunchUrlQueryParameters();
}

static void discard_frames(SheprdrMoonlightSession *stream) {
    while (stream->frames_count != 0) {
        free(stream->frames[stream->next]);
        stream->next = (stream->next + 1) % frames_capacity;
        stream->frames_count--;
    }
    stream->queued_bytes = 0;
    stream->needs_keyframe = true;
}

static int video_setup(int format, int width, int height, int rate, void *context, int flags) {
    (void)rate;
    (void)flags;
    if (format != VIDEO_FORMAT_H264 || width < 1 || width > 8192 || height < 1 || height > 8192) return -1;
    SheprdrMoonlightSession *stream = context;
    pthread_mutex_lock(&stream->lock);
    stream->status.width = (uint16_t)width;
    stream->status.height = (uint16_t)height;
    pthread_mutex_unlock(&stream->lock);
    return 0;
}

static SheprdrMoonlightFrame *copy_decode_unit(PDECODE_UNIT unit, uint64_t generation) {
    if (unit->fullLength <= 0 || unit->fullLength > max_frame_bytes) return NULL;
    const size_t length = (size_t)unit->fullLength;
    SheprdrMoonlightFrame *frame = malloc(sizeof(*frame) + length);
    if (frame == NULL) return NULL;
    frame->generation = generation;
    frame->length = length;
    frame->sequence = (uint32_t)unit->frameNumber;
    size_t offset = 0;
    for (PLENTRY entry = unit->bufferList; entry != NULL; entry = entry->next) {
        if (entry->data == NULL || entry->length <= 0 || (size_t)entry->length > length - offset) {
            free(frame);
            return NULL;
        }
        memcpy(frame->bytes + offset, entry->data, (size_t)entry->length);
        offset += (size_t)entry->length;
    }
    if (offset != length) {
        free(frame);
        return NULL;
    }
    return frame;
}

static int video_frame(PDECODE_UNIT unit) {
    SheprdrMoonlightSession *stream = atomic_load(&active_stream);
    if (stream == NULL) return DR_OK;
    pthread_mutex_lock(&stream->lock);
    if (stream->stopping || stream->terminated) {
        pthread_mutex_unlock(&stream->lock);
        return DR_OK;
    }
    stream->status.frame_revision++;
    // Hosts that report processing latency mark repeated frames with zero.
    if (unit->frameHostProcessingLatency != 0) stream->reports_latency = true;
    if (!stream->reports_latency || unit->frameHostProcessingLatency != 0) {
#ifdef __APPLE__
        stream->status.last_damage_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
#else
        struct timespec now;
        if (clock_gettime(CLOCK_MONOTONIC, &now) == 0) {
            stream->status.last_damage_ns = (uint64_t)now.tv_sec * 1000000000 + now.tv_nsec;
        }
#endif
    }
    if (stream->video_paused) {
        pthread_mutex_unlock(&stream->lock);
        return DR_OK;
    }
    const bool keyframe = unit->frameType == FRAME_TYPE_IDR;
    SheprdrMoonlightFrame *frame = copy_decode_unit(unit, stream->generation);
    if (frame == NULL || stream->frames_count >= frames_capacity ||
        frame->length > max_queue_bytes - stream->queued_bytes) {
        discard_frames(stream);
    }
    if (frame == NULL || (stream->needs_keyframe && !keyframe)) {
        pthread_mutex_unlock(&stream->lock);
        free(frame);
        return DR_NEED_IDR;
    }
    const size_t slot = (stream->next + stream->frames_count) % frames_capacity;
    stream->frames[slot] = frame;
    stream->frames_count++;
    stream->queued_bytes += frame->length;
    stream->needs_keyframe = false;
    pthread_mutex_unlock(&stream->lock);
    return DR_OK;
}

static void stage_starting(int stage) {
    (void)stage;
    SheprdrMoonlightSession *stream = atomic_load(&active_stream);
    pthread_mutex_lock(&stream->lock);
    if (stream->stopping) LiInterruptConnection();
    pthread_mutex_unlock(&stream->lock);
}

static void connection_terminated(int error) {
    pthread_mutex_lock(&termination_lock);
    SheprdrMoonlightSession *stream = atomic_load(&active_stream);
    if (stream != NULL) {
        pthread_mutex_lock(&stream->lock);
        if (!stream->stopping && !stream->terminated &&
            (stream->status.phase == SHEPRDR_MOONLIGHT_CONNECTING || stream->status.phase == SHEPRDR_MOONLIGHT_READY)) {
            stream->terminated = true;
            stream->status.error_code = error;
            discard_frames(stream);
            pthread_cond_signal(&stream->changed);
        }
        pthread_mutex_unlock(&stream->lock);
    }
    pthread_mutex_unlock(&termination_lock);
}

static void *stream_worker(void *context) {
    SheprdrMoonlightSession *stream = context;
    CONNECTION_LISTENER_CALLBACKS listener;
    LiInitializeConnectionCallbacks(&listener);
    listener.stageStarting = stage_starting;
    listener.connectionTerminated = connection_terminated;
    DECODER_RENDERER_CALLBACKS decoder;
    LiInitializeVideoCallbacks(&decoder);
    decoder.setup = video_setup;
    decoder.submitDecodeUnit = video_frame;

    pthread_mutex_lock(&stream->lock);
    const bool start = !stream->stopping;
    pthread_mutex_unlock(&stream->lock);
    const int result = start ? LiStartConnection(&stream->server, &stream->config, &listener, &decoder,
                                                 NULL, stream, 0, NULL, 0) : -1;
    pthread_mutex_lock(&stream->lock);
    if (result == 0) {
        stream->status.phase = SHEPRDR_MOONLIGHT_READY;
        while (!stream->stopping && !stream->terminated) {
            pthread_cond_wait(&stream->changed, &stream->lock);
        }
        // ENet reports an unexpected disconnect as -1. The same value from
        // LiStartConnection can instead mean a permanent setup error.
        if (stream->terminated && stream->status.error_code == -1) stream->status.error_code = ECONNRESET;
    } else {
        stream->status.error_code = result;
    }
    stream->status.phase = stream->stopping || (stream->terminated && stream->status.error_code == 0)
        ? SHEPRDR_MOONLIGHT_STOPPED : SHEPRDR_MOONLIGHT_FAILED;
    discard_frames(stream);
    pthread_mutex_unlock(&stream->lock);
    if (result == 0) LiStopConnection();

    pthread_mutex_lock(&stream->lock);
    stream->finished = true;
    pthread_mutex_unlock(&stream->lock);
    retire_stream();
    return NULL;
}

static bool setup_stream(SheprdrMoonlightSession *stream, const SheprdrMoonlightOptions *options) {
    LiInitializeServerInformation(&stream->server);
    stream->server.address = strdup(options->host);
    stream->server.serverInfoAppVersion = strdup(options->app_version);
    stream->server.rtspSessionUrl = strdup(options->rtsp_url);
    stream->server.serverInfoGfeVersion = options->gfe_version == NULL ? NULL : strdup(options->gfe_version);
    stream->server.serverCodecModeSupport = (int)options->server_codec_modes;
    if (stream->server.address == NULL || stream->server.serverInfoAppVersion == NULL ||
        stream->server.rtspSessionUrl == NULL ||
        (options->gfe_version != NULL && stream->server.serverInfoGfeVersion == NULL)) {
        return false;
    }
    LiInitializeStreamConfiguration(&stream->config);
    stream->config.width = options->width;
    stream->config.height = options->height;
    stream->config.fps = options->fps;
    stream->config.bitrate = (int)options->bitrate;
    stream->config.packetSize = 1024;
    stream->config.streamingRemotely = STREAM_CFG_AUTO;
    stream->config.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    stream->config.supportedVideoFormats = VIDEO_FORMAT_H264;
    stream->config.encryptionFlags = ENCFLG_ALL;
    memcpy(stream->config.remoteInputAesKey, options->key, 16);
    memcpy(stream->config.remoteInputAesIv, options->iv, 16);
    return true;
}

SheprdrMoonlightSession *sheprdr_moonlight_start(const SheprdrMoonlightOptions *options) {
    if (options == NULL || options->host == NULL || options->host[0] == '\0' ||
        options->app_version == NULL || options->rtsp_url == NULL || options->key == NULL || options->iv == NULL ||
        options->generation == 0 || options->width < 1 || options->width > 8192 ||
        options->height < 1 || options->height > 8192 || options->fps < 1 ||
        options->bitrate < 1 || options->bitrate > INT32_MAX || options->server_codec_modes > INT32_MAX) {
        return NULL;
    }
    SheprdrMoonlightSession *stream = calloc(1, sizeof(*stream));
    if (stream == NULL) return NULL;
    if (pthread_mutex_init(&stream->lock, NULL) != 0) {
        free(stream);
        return NULL;
    }
    if (pthread_cond_init(&stream->changed, NULL) != 0) {
        pthread_mutex_destroy(&stream->lock);
        free(stream);
        return NULL;
    }
    stream->generation = options->generation;
    stream->needs_keyframe = true;
    stream->status.phase = SHEPRDR_MOONLIGHT_CONNECTING;
    if (!setup_stream(stream, options)) {
        sheprdr_moonlight_destroy(stream);
        return NULL;
    }
    SheprdrMoonlightSession *unowned = NULL;
    if (!atomic_compare_exchange_strong(&active_stream, &unowned, stream)) {
        sheprdr_moonlight_destroy(stream);
        return NULL;
    }
    if (pthread_create(&stream->worker, NULL, stream_worker, stream) != 0) {
        retire_stream();
        sheprdr_moonlight_destroy(stream);
        return NULL;
    }
    stream->worker_created = true;
    return stream;
}

void sheprdr_moonlight_stop(SheprdrMoonlightSession *stream) {
    if (!stream->worker_created) return;
    pthread_mutex_lock(&stream->lock);
    stream->stopping = true;
    if (!stream->finished) {
        if (stream->status.phase == SHEPRDR_MOONLIGHT_CONNECTING) LiInterruptConnection();
        pthread_cond_signal(&stream->changed);
    }
    pthread_mutex_unlock(&stream->lock);
    pthread_join(stream->worker, NULL);
    stream->worker_created = false;
    pthread_mutex_lock(&stream->lock);
    stream->status.phase = SHEPRDR_MOONLIGHT_STOPPED;
    pthread_mutex_unlock(&stream->lock);
}

void sheprdr_moonlight_destroy(SheprdrMoonlightSession *stream) {
    if (stream == NULL) return;
    sheprdr_moonlight_stop(stream);
    free((void *)stream->server.address);
    free((void *)stream->server.serverInfoAppVersion);
    free((void *)stream->server.serverInfoGfeVersion);
    free((void *)stream->server.rtspSessionUrl);
    OPENSSL_cleanse(&stream->config, sizeof(stream->config));
    pthread_cond_destroy(&stream->changed);
    pthread_mutex_destroy(&stream->lock);
    free(stream);
}

SheprdrMoonlightStatus sheprdr_moonlight_status(SheprdrMoonlightSession *stream) {
    pthread_mutex_lock(&stream->lock);
    const SheprdrMoonlightStatus status = stream->status;
    pthread_mutex_unlock(&stream->lock);
    return status;
}

SheprdrMoonlightFrame *sheprdr_moonlight_take_frame(SheprdrMoonlightSession *stream) {
    pthread_mutex_lock(&stream->lock);
    SheprdrMoonlightFrame *frame = NULL;
    if (stream->status.phase == SHEPRDR_MOONLIGHT_READY && !stream->stopping && stream->frames_count != 0) {
        frame = stream->frames[stream->next];
        stream->next = (stream->next + 1) % frames_capacity;
        stream->frames_count--;
        stream->queued_bytes -= frame->length;
    }
    pthread_mutex_unlock(&stream->lock);
    return frame;
}

void sheprdr_moonlight_frame_free(SheprdrMoonlightFrame *frame) { free(frame); }
const uint8_t *sheprdr_moonlight_frame_data(const SheprdrMoonlightFrame *frame) { return frame->bytes; }
size_t sheprdr_moonlight_frame_size(const SheprdrMoonlightFrame *frame) { return frame->length; }
uint64_t sheprdr_moonlight_frame_generation(const SheprdrMoonlightFrame *frame) { return frame->generation; }
uint32_t sheprdr_moonlight_frame_sequence(const SheprdrMoonlightFrame *frame) { return frame->sequence; }

static bool can_send(SheprdrMoonlightSession *stream) {
    return stream->status.phase == SHEPRDR_MOONLIGHT_READY && !stream->stopping && !stream->terminated;
}

void sheprdr_moonlight_set_video_paused(SheprdrMoonlightSession *stream, bool paused) {
    pthread_mutex_lock(&stream->lock);
    if (can_send(stream) && stream->video_paused != paused) {
        stream->video_paused = paused;
        if (paused) discard_frames(stream);
        else LiRequestIdrFrame();
    }
    pthread_mutex_unlock(&stream->lock);
}

void sheprdr_moonlight_request_keyframe(SheprdrMoonlightSession *stream) {
    pthread_mutex_lock(&stream->lock);
    if (can_send(stream)) {
        discard_frames(stream);
        LiRequestIdrFrame();
    }
    pthread_mutex_unlock(&stream->lock);
}

bool sheprdr_moonlight_key(SheprdrMoonlightSession *stream, uint16_t key, bool down, uint8_t modifiers) {
    pthread_mutex_lock(&stream->lock);
    const bool sent = can_send(stream) &&
        LiSendKeyboardEvent((short)key, down ? KEY_ACTION_DOWN : KEY_ACTION_UP, (char)modifiers) == 0;
    pthread_mutex_unlock(&stream->lock);
    return sent;
}

bool sheprdr_moonlight_text(SheprdrMoonlightSession *stream, const char *utf8, size_t length) {
    if (!utf8 || length == 0 || length > 1024 * 1024) return false;
    pthread_mutex_lock(&stream->lock);
    const bool ok = can_send(stream) &&
        LiSendUtf8TextEvent(utf8, (unsigned int)length) == 0;
    pthread_mutex_unlock(&stream->lock);
    return ok;
}

bool sheprdr_moonlight_pointer(SheprdrMoonlightSession *stream, uint16_t x, uint16_t y) {
    pthread_mutex_lock(&stream->lock);
    const bool sent = can_send(stream) && x < stream->status.width && y < stream->status.height &&
        LiSendMousePositionEvent((short)x, (short)y, (short)stream->status.width, (short)stream->status.height) == 0;
    pthread_mutex_unlock(&stream->lock);
    return sent;
}

bool sheprdr_moonlight_button(SheprdrMoonlightSession *stream, uint8_t button, bool down) {
    pthread_mutex_lock(&stream->lock);
    const bool sent = can_send(stream) &&
        LiSendMouseButtonEvent(down ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE, button) == 0;
    pthread_mutex_unlock(&stream->lock);
    return sent;
}

bool sheprdr_moonlight_scroll(SheprdrMoonlightSession *stream, int16_t vertical, int16_t horizontal) {
    pthread_mutex_lock(&stream->lock);
    const bool sent = can_send(stream) &&
        (vertical == 0 || LiSendHighResScrollEvent(vertical) == 0) &&
        (horizontal == 0 || LiSendHighResHScrollEvent(horizontal) == 0);
    pthread_mutex_unlock(&stream->lock);
    return sent;
}
