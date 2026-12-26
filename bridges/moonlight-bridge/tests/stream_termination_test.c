// Drive the actual worker and listener without opening a network connection.
#include "../moonlight_ipc.h"
static bool interrupt_update(int fd, MlHeader header, const void *body);
#define ml_send interrupt_update
#define LiStartConnection fake_start
#define LiStopConnection fake_stop
#define LiSendHighResScrollEvent fake_vertical
#define LiSendHighResHScrollEvent fake_horizontal
#include "../moonlight_session.c"
#undef ml_send
#include <errno.h>
#include <stdio.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

static int start_result;
static ConnListenerConnectionTerminated terminate;
static enum { NO_CALLBACK, BEFORE_RETURN, RACE_RETIREMENT } callback_timing;
static pthread_t late;
static uint32_t partial_kind;
static short vertical, horizontal;
static int vertical_result, horizontal_result;

int fake_vertical(short delta) {
    vertical = delta;
    return vertical_result;
}

int fake_horizontal(short delta) {
    horizontal = delta;
    return horizontal_result;
}

// A timed-out write can leave only the last byte missing. Let the next send
// succeed, as it would when the stalled reader resumes after the timeout.
static bool interrupt_update(int fd, MlHeader header, const void *body) {
    if (header.kind != partial_kind) return ml_send(fd, header, body);
    size_t prefix = sizeof(header) - (header.kind == ML_STATUS);
    CHECK(write(fd, &header, prefix) == (ssize_t)prefix);
    if (prefix == sizeof(header)) CHECK(write(fd, body, header.size - 1) == header.size - 1);
    errno = EAGAIN;
    return false;
}

int fake_start(PSERVER_INFORMATION server, PSTREAM_CONFIGURATION config,
               PCONNECTION_LISTENER_CALLBACKS listener, PDECODER_RENDERER_CALLBACKS video,
               PAUDIO_RENDERER_CALLBACKS audio, void *video_context, int video_flags,
               void *audio_context, int audio_flags) {
    (void)server; (void)config; (void)video; (void)audio;
    (void)video_context; (void)video_flags; (void)audio_context; (void)audio_flags;
    terminate = listener->connectionTerminated;
    return start_result;
}

static void *late_termination(void *context) {
    (void)context;
    terminate(-1);
    return NULL;
}

void fake_stop(void) {
    if (callback_timing == NO_CALLBACK) return;
    CHECK(pthread_create(&late, NULL, late_termination, NULL) == 0);
    if (callback_timing == BEFORE_RETURN) CHECK(pthread_join(late, NULL) == 0);
}

static SheprdrMoonlightStatus run_stream(int start, int termination) {
    SheprdrMoonlightSession stream = {
        .lock = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER,
        .status.phase = SHEPRDR_MOONLIGHT_CONNECTING,
    };
    start_result = start;
    atomic_store(&active_stream, &stream);
    CHECK(pthread_create(&stream.worker, NULL, stream_worker, &stream) == 0);
    if (start == 0) {
        const struct timespec delay = {.tv_nsec = 1000000};
        for (int i = 0; i < 2000 && sheprdr_moonlight_status(&stream).phase == SHEPRDR_MOONLIGHT_CONNECTING; i++) {
            nanosleep(&delay, NULL);
        }
        CHECK(sheprdr_moonlight_status(&stream).phase == SHEPRDR_MOONLIGHT_READY);
        terminate(termination);
    }
    CHECK(pthread_join(stream.worker, NULL) == 0);
    CHECK(pthread_cond_destroy(&stream.changed) == 0);
    CHECK(pthread_mutex_destroy(&stream.lock) == 0);
    return stream.status;
}

static void partial_update_ends_at_eof(uint32_t kind) {
    int pair[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    SheprdrMoonlightSession stream = {
        .lock = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER,
        .status.phase = SHEPRDR_MOONLIGHT_CONNECTING, .channel = &pair[0],
    };
    if (kind == ML_VIDEO) {
        stream.frames[0] = calloc(1, sizeof(SheprdrMoonlightFrame) + 4);
        CHECK(stream.frames[0] != NULL);
        stream.frames[0]->length = stream.queued_bytes = 4;
        stream.frames_count = 1;
    } else if (kind == ML_PCM) {
        stream.audio_epoch = stream.audio_count = 1;
        stream.audio[0].size = 4;
    }
    partial_kind = kind;
    stream_worker(&stream);
    partial_kind = 0;
    MlHeader header;
    if (kind == ML_STATUS) {
        CHECK(!ml_read_body(pair[1], &header, sizeof(header)));
    } else {
        SheprdrMoonlightStatus status;
        CHECK(ml_read_header(pair[1], &header) && header.kind == ML_STATUS);
        CHECK(ml_read_body(pair[1], &status, sizeof(status)) && status.phase == SHEPRDR_MOONLIGHT_READY);
        CHECK(ml_read_header(pair[1], &header) && header.kind == kind && header.size == 4);
        uint8_t payload[4];
        CHECK(!ml_read_body(pair[1], payload, sizeof(payload)));
    }
    CHECK(read(pair[1], &header, 1) == 0);
    close(pair[0]);
    close(pair[1]);
    CHECK(pthread_cond_destroy(&stream.changed) == 0);
    CHECK(pthread_mutex_destroy(&stream.lock) == 0);
}

static void optional_wheel_extension(void) {
    SheprdrMoonlightSession stream = {
        .lock = PTHREAD_MUTEX_INITIALIZER, .status.phase = SHEPRDR_MOONLIGHT_READY,
    };
    const MlHeader diagonal = {ML_SCROLL, 0, (uint16_t)-7, 9};
    horizontal_result = LI_ERR_UNSUPPORTED;
    CHECK(handle_control(-1, &stream, diagonal));
    CHECK(vertical == -7 && horizontal == 9);
    CHECK(handle_control(-1, &stream, (MlHeader){ML_SCROLL, 0, 0, (uint16_t)-15}));
    CHECK(horizontal == -15);
    CHECK(handle_control(-1, &stream, (MlHeader){ML_SCROLL, 0, 21, 0}) && vertical == 21);
    // A queue failure or a rejected standard vertical wheel is still fatal.
    horizontal_result = -2;
    CHECK(!handle_control(-1, &stream, diagonal));
    vertical_result = LI_ERR_UNSUPPORTED;
    horizontal_result = 0;
    CHECK(!handle_control(-1, &stream, diagonal));
    CHECK(pthread_mutex_destroy(&stream.lock) == 0);
}

int main(void) {
    optional_wheel_extension();
    partial_update_ends_at_eof(ML_VIDEO);
    partial_update_ends_at_eof(ML_PCM);
    partial_update_ends_at_eof(ML_STATUS);
    const SheprdrMoonlightStatus lost = run_stream(0, -1);
    CHECK(lost.phase == SHEPRDR_MOONLIGHT_FAILED && lost.error_code == ECONNRESET);
    const SheprdrMoonlightStatus rejected = run_stream(-1, 0);
    CHECK(rejected.phase == SHEPRDR_MOONLIGHT_FAILED && rejected.error_code == -1);
    const SheprdrMoonlightStatus graceful = run_stream(0, 0);
    CHECK(graceful.phase == SHEPRDR_MOONLIGHT_STOPPED && graceful.error_code == 0);
    // The upstream AsyncTerm thread can arrive during LiStopConnection or
    // after the worker and its entire session have already been destroyed.
    callback_timing = BEFORE_RETURN;
    const SheprdrMoonlightStatus retired = run_stream(0, 0);
    CHECK(retired.phase == SHEPRDR_MOONLIGHT_STOPPED && retired.error_code == 0);
    callback_timing = RACE_RETIREMENT;
    const SheprdrMoonlightStatus raced = run_stream(0, 0);
    CHECK(pthread_join(late, NULL) == 0);
    CHECK(raced.phase == SHEPRDR_MOONLIGHT_STOPPED && raced.error_code == 0);
    CHECK(atomic_load(&active_stream) == NULL);
    terminate(-1);
    return 0;
}
