#include "moonlight_ipc.h"

#include <errno.h>
#include <openssl/crypto.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

// No libmoonlight symbols or process-global session in the AppKit process.
enum { max_frames = 24, max_bytes = 16 * 1024 * 1024, max_controls = 256, max_text = 1024 * 1024 };

struct SheprdrMoonlightFrame {
    uint64_t generation;
    uint32_t sequence, length;
    uint8_t bytes[];
};

typedef struct {
    MlHeader header;
    uint8_t *body;
} Control;

struct SheprdrMoonlightSession {
    pthread_mutex_t lock;
    pthread_cond_t pending;
    pthread_t reader, writer;
    int fd;
    pid_t child;
    MlStart start;
    uint64_t generation;
    SheprdrMoonlightStatus status;
    bool draining, closing, paused, needs_keyframe;
    SheprdrMoonlightAudio audio;
    void *audio_context;
    uint32_t audio_epoch;
    Control controls[max_controls];
    size_t input_head, input_count, input_bytes;
    SheprdrMoonlightFrame *frames[max_frames];
    size_t next, count, bytes;
};

const char *sheprdr_moonlight_launch_parameters(void) {
    // Pinned Moonlight revision. The isolation test compares this to the
    // actual LiGetLaunchUrlQueryParameters when the dependency changes.
    return "&corever=1";
}

static void discard_frames(SheprdrMoonlightSession *stream) {
    while (stream->count) {
        free(stream->frames[stream->next]);
        stream->next = (stream->next + 1) % max_frames;
        stream->count--;
    }
    stream->bytes = 0;
    stream->needs_keyframe = true;
}

static void finish(SheprdrMoonlightSession *stream, SheprdrMoonlightPhase phase, int error) {
    stream->closing = true;
    stream->status.phase = stream->draining ? SHEPRDR_MOONLIGHT_STOPPED : phase;
    stream->status.error_code = stream->draining ? 0 : error;
    discard_frames(stream);
    shutdown(stream->fd, SHUT_RDWR);
    pthread_cond_broadcast(&stream->pending);
}

static bool ready(SheprdrMoonlightSession *stream) {
    return !stream->closing && stream->status.phase == SHEPRDR_MOONLIGHT_READY;
}

// Called under lock. AppKit never blocks on a child or on the socket buffer.
static bool enqueue(SheprdrMoonlightSession *stream, MlHeader header, const void *body) {
    if (!ready(stream)) return false;
    size_t tail = (stream->input_head + stream->input_count) % max_controls;
    if (header.kind == ML_POINTER && stream->input_count) {
        Control *last = &stream->controls[(tail + max_controls - 1) % max_controls];
        if (last->header.kind == ML_POINTER) {
            last->header = header;
            return true;
        }
    }
    if (header.size > max_text - stream->input_bytes) return false;
    if (stream->input_count == max_controls) {
        // Silently dropping a key-up on a wedged peer would strand a modifier.
        finish(stream, SHEPRDR_MOONLIGHT_FAILED, ENOBUFS);
        return false;
    }
    uint8_t *copy = header.size ? OPENSSL_memdup(body, header.size) : NULL;
    if (header.size && !copy) return false;
    stream->controls[tail] = (Control){header, copy};
    stream->input_count++;
    stream->input_bytes += header.size;
    pthread_cond_signal(&stream->pending);
    return true;
}

static void *write_controls(void *context) {
    SheprdrMoonlightSession *stream = context;
    MlHeader launch = {ML_START, sizeof(stream->start)};
    bool sent = ml_send(stream->fd, launch, &stream->start);
    OPENSSL_cleanse(&stream->start, sizeof(stream->start));
    pthread_mutex_lock(&stream->lock);
    while (!stream->closing && sent) {
        if (!stream->input_count) {
            if (stream->draining) {
                // Leave the read half open until the helper consumes releases
                // and returns EOF. Shutting down both ends can race video writes.
                shutdown(stream->fd, SHUT_WR);
                break;
            }
            pthread_cond_wait(&stream->pending, &stream->lock);
            continue;
        }
        Control next = stream->controls[stream->input_head];
        stream->input_head = (stream->input_head + 1) % max_controls;
        stream->input_count--;
        stream->input_bytes -= next.header.size;
        bool release = (next.header.kind == ML_KEY && !(next.header.flags & 0x100)) ||
                       (next.header.kind == ML_BUTTON && !next.header.flags);
        bool deliver = !stream->draining || release;
        pthread_mutex_unlock(&stream->lock);
        if (deliver) sent = ml_send(stream->fd, next.header, next.body);
        OPENSSL_clear_free(next.body, next.header.size);
        pthread_mutex_lock(&stream->lock);
    }
    if (!stream->closing && !sent) finish(stream, SHEPRDR_MOONLIGHT_FAILED, EPIPE);
    pthread_mutex_unlock(&stream->lock);
    return NULL;
}

static bool receive_video(SheprdrMoonlightSession *stream, MlHeader header) {
    SheprdrMoonlightFrame *frame = malloc(sizeof(*frame) + header.size);
    if (!frame) return false;
    if (!ml_read_body(stream->fd, frame->bytes, header.size)) {
        free(frame);
        return false;
    }
    frame->generation = stream->generation;
    frame->sequence = header.value;
    frame->length = header.size;
    pthread_mutex_lock(&stream->lock);
    if (ready(stream) && !stream->paused) {
        if (stream->count == max_frames || frame->length > max_bytes - stream->bytes) {
            discard_frames(stream);
            if (!header.flags) enqueue(stream, (MlHeader){ML_KEYFRAME}, NULL);
        }
        if (!stream->needs_keyframe || header.flags) {
            size_t tail = (stream->next + stream->count) % max_frames;
            stream->frames[tail] = frame;
            stream->count++;
            stream->bytes += frame->length;
            stream->needs_keyframe = false;
            frame = NULL;
        }
    }
    pthread_mutex_unlock(&stream->lock);
    free(frame);
    return true;
}

static void request_audio(SheprdrMoonlightSession *stream) {
    enqueue(stream, (MlHeader){ML_AUDIO, 0, stream->audio != NULL, stream->audio_epoch}, NULL);
}

static bool receive_audio(SheprdrMoonlightSession *stream, MlHeader header) {
    int16_t samples[ML_AUDIO_FRAMES * ML_AUDIO_CHANNELS];
    if (!ml_read_body(stream->fd, samples, header.size)) return false;
    pthread_mutex_lock(&stream->lock);
    // Reject old PCM that was already in flight when the user muted or resumed.
    bool current = ready(stream) && !stream->paused && stream->audio_epoch == header.value;
    SheprdrMoonlightAudio callback = current ? stream->audio : NULL;
    void *context = stream->audio_context;
    pthread_mutex_unlock(&stream->lock);
    if (callback) callback(context, samples, header.size / sizeof(int16_t));
    return true;
}

static bool receive_status(SheprdrMoonlightSession *stream) {
    SheprdrMoonlightStatus status;
    if (!ml_read_body(stream->fd, &status, sizeof(status))) return false;
    if (status.phase == SHEPRDR_MOONLIGHT_READY) {
        if (!status.width || status.width > 8192 || !status.height || status.height > 8192) return false;
    } else if (status.phase != SHEPRDR_MOONLIGHT_STOPPED && status.phase != SHEPRDR_MOONLIGHT_FAILED) {
        return false;
    }
    pthread_mutex_lock(&stream->lock);
    if (!stream->closing && !stream->draining) {
        const bool connecting = stream->status.phase == SHEPRDR_MOONLIGHT_CONNECTING;
        stream->status = status;
        if (status.phase != SHEPRDR_MOONLIGHT_READY) finish(stream, status.phase, status.error_code);
        else if (connecting && stream->audio) request_audio(stream);
    }
    bool running = !stream->closing;
    pthread_mutex_unlock(&stream->lock);
    return running;
}

static void *read_stream(void *context) {
    SheprdrMoonlightSession *stream = context;
    MlHeader header;
    while (ml_read_header(stream->fd, &header)) {
        if (header.kind == ML_VIDEO) {
            if (!receive_video(stream, header)) break;
        } else if (header.kind == ML_STATUS) {
            if (!receive_status(stream)) break;
        } else if (header.kind == ML_PCM) {
            if (!receive_audio(stream, header)) break;
        } else break;
    }
    pthread_mutex_lock(&stream->lock);
    if (!stream->closing) finish(stream, SHEPRDR_MOONLIGHT_FAILED, EPIPE);
    pthread_mutex_unlock(&stream->lock);
    ml_reap(stream->child);
    return NULL;
}

SheprdrMoonlightSession *sheprdr_moonlight_start(const SheprdrMoonlightOptions *options) {
    SheprdrMoonlightSession *stream = calloc(1, sizeof(*stream));
    if (!stream) return NULL;
    if (!ml_pack_start(options, &stream->start) || pthread_mutex_init(&stream->lock, NULL) != 0) goto cleanup;
    if (pthread_cond_init(&stream->pending, NULL) != 0) goto destroy_lock;
    stream->generation = options->generation;
    stream->status.phase = SHEPRDR_MOONLIGHT_CONNECTING;
    stream->needs_keyframe = true;
    stream->fd = ml_spawn(&stream->child);
    if (stream->fd < 0) goto destroy_condition;
    if (pthread_create(&stream->writer, NULL, write_controls, stream) == 0) {
        if (pthread_create(&stream->reader, NULL, read_stream, stream) == 0) return stream;
        pthread_mutex_lock(&stream->lock);
        finish(stream, SHEPRDR_MOONLIGHT_STOPPED, 0);
        pthread_mutex_unlock(&stream->lock);
        pthread_join(stream->writer, NULL);
    }
    close(stream->fd);
    ml_reap(stream->child);
destroy_condition:
    pthread_cond_destroy(&stream->pending);
destroy_lock:
    pthread_mutex_destroy(&stream->lock);
cleanup:
    OPENSSL_cleanse(&stream->start, sizeof(stream->start));
    free(stream);
    return NULL;
}

void sheprdr_moonlight_begin_stop(SheprdrMoonlightSession *stream) {
    if (!stream) return;
    pthread_mutex_lock(&stream->lock);
    if (ready(stream)) {
        stream->draining = true;
        stream->status.phase = SHEPRDR_MOONLIGHT_STOPPED;
        pthread_cond_signal(&stream->pending);
    } else if (stream->status.phase == SHEPRDR_MOONLIGHT_CONNECTING) {
        finish(stream, SHEPRDR_MOONLIGHT_STOPPED, 0);
    }
    pthread_mutex_unlock(&stream->lock);
}

void sheprdr_moonlight_stop(SheprdrMoonlightSession *stream) {
    if (!stream || stream->fd < 0) return;
    sheprdr_moonlight_begin_stop(stream);
    pthread_mutex_lock(&stream->lock);
    // Give the helper a short grace period to consume releases off AppKit.
    struct timespec deadline;
    if (stream->draining && !stream->closing && clock_gettime(CLOCK_REALTIME, &deadline) == 0) {
        deadline.tv_nsec += 150000000;
        if (deadline.tv_nsec >= 1000000000) {
            deadline.tv_sec++;
            deadline.tv_nsec -= 1000000000;
        }
        while (!stream->closing && pthread_cond_timedwait(&stream->pending, &stream->lock, &deadline) == 0) {}
    }
    finish(stream, SHEPRDR_MOONLIGHT_STOPPED, 0);
    pthread_mutex_unlock(&stream->lock);
    pthread_join(stream->writer, NULL);
    pthread_join(stream->reader, NULL);
    close(stream->fd);
    stream->fd = -1;
    for (size_t i = 0; i < stream->input_count; i++) {
        Control *control = &stream->controls[(stream->input_head + i) % max_controls];
        OPENSSL_clear_free(control->body, control->header.size);
    }
}

void sheprdr_moonlight_destroy(SheprdrMoonlightSession *stream) {
    if (!stream) return;
    sheprdr_moonlight_stop(stream);
    pthread_cond_destroy(&stream->pending);
    pthread_mutex_destroy(&stream->lock);
    free(stream);
}

SheprdrMoonlightStatus sheprdr_moonlight_status(SheprdrMoonlightSession *stream) {
    pthread_mutex_lock(&stream->lock);
    SheprdrMoonlightStatus status = stream->status;
    pthread_mutex_unlock(&stream->lock);
    return status;
}

SheprdrMoonlightFrame *sheprdr_moonlight_take_frame(SheprdrMoonlightSession *stream) {
    pthread_mutex_lock(&stream->lock);
    SheprdrMoonlightFrame *frame = NULL;
    if (ready(stream) && stream->count) {
        frame = stream->frames[stream->next];
        stream->next = (stream->next + 1) % max_frames;
        stream->count--;
        stream->bytes -= frame->length;
    }
    pthread_mutex_unlock(&stream->lock);
    return frame;
}

void sheprdr_moonlight_frame_free(SheprdrMoonlightFrame *frame) { free(frame); }
const uint8_t *sheprdr_moonlight_frame_data(const SheprdrMoonlightFrame *frame) { return frame->bytes; }
size_t sheprdr_moonlight_frame_size(const SheprdrMoonlightFrame *frame) { return frame->length; }
uint64_t sheprdr_moonlight_frame_generation(const SheprdrMoonlightFrame *frame) { return frame->generation; }
uint32_t sheprdr_moonlight_frame_sequence(const SheprdrMoonlightFrame *frame) { return frame->sequence; }

void sheprdr_moonlight_set_video_paused(SheprdrMoonlightSession *stream, bool paused) {
    pthread_mutex_lock(&stream->lock);
    if (stream->paused != paused && enqueue(stream, (MlHeader){ML_PAUSE, 0, paused}, NULL)) {
        stream->paused = paused;
        if (paused) discard_frames(stream);
    }
    pthread_mutex_unlock(&stream->lock);
}

void sheprdr_moonlight_request_keyframe(SheprdrMoonlightSession *stream) {
    pthread_mutex_lock(&stream->lock);
    if (enqueue(stream, (MlHeader){ML_KEYFRAME}, NULL)) discard_frames(stream);
    pthread_mutex_unlock(&stream->lock);
}

void sheprdr_moonlight_set_audio(SheprdrMoonlightSession *stream, SheprdrMoonlightAudio callback, void *context) {
    pthread_mutex_lock(&stream->lock);
    if (!stream->closing && (stream->audio != callback || stream->audio_context != context)) {
        stream->audio = callback;
        stream->audio_context = context;
        if (++stream->audio_epoch == 0) stream->audio_epoch++;
        if (ready(stream)) request_audio(stream);
    }
    pthread_mutex_unlock(&stream->lock);
}

static bool send_control(SheprdrMoonlightSession *stream, MlHeader header, const void *body) {
    pthread_mutex_lock(&stream->lock);
    bool valid = header.kind != ML_POINTER ||
        (header.value < stream->status.width && header.flags < stream->status.height);
    bool accepted = valid && enqueue(stream, header, body);
    pthread_mutex_unlock(&stream->lock);
    return accepted;
}

bool sheprdr_moonlight_key(SheprdrMoonlightSession *stream, uint16_t key, bool down, uint8_t modifiers) {
    return send_control(stream, (MlHeader){ML_KEY, 0, key, (down ? 0x100u : 0u) | modifiers}, NULL);
}

bool sheprdr_moonlight_text(SheprdrMoonlightSession *stream, const char *utf8, size_t length) {
    return utf8 && length && length <= max_text && send_control(stream, (MlHeader){ML_TEXT, (uint32_t)length}, utf8);
}

bool sheprdr_moonlight_pointer(SheprdrMoonlightSession *stream, uint16_t x, uint16_t y) {
    return send_control(stream, (MlHeader){ML_POINTER, 0, x, y}, NULL);
}

bool sheprdr_moonlight_button(SheprdrMoonlightSession *stream, uint8_t button, bool down) {
    return send_control(stream, (MlHeader){ML_BUTTON, 0, button, down}, NULL);
}

bool sheprdr_moonlight_scroll(SheprdrMoonlightSession *stream, int16_t vertical, int16_t horizontal) {
    return send_control(stream, (MlHeader){ML_SCROLL, 0, (uint16_t)vertical, (uint16_t)horizontal}, NULL);
}
