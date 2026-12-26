// Hold the writer still to exercise the actual bounded queues deterministically.
#include "../moonlight_ipc.h"
static bool hold_after_key_down(int fd, MlHeader header, const void *body);
#define ml_send hold_after_key_down
#include "../moonlight_client.c"
#undef ml_send
#include <stdatomic.h>
#include <stdio.h>
#include <time.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

static void frame(SheprdrMoonlightSession *stream, int peer, uint32_t sequence, bool keyframe) {
    uint8_t bytes[] = {0, 0, 1, keyframe ? 0x65 : 0x41};
    CHECK(write(peer, bytes, sizeof(bytes)) == sizeof(bytes));
    CHECK(receive_video(stream, (MlHeader){ML_VIDEO, sizeof(bytes), sequence, keyframe}));
}

static SheprdrMoonlightSession *disconnecting;
static bool capture_pending;
static _Atomic bool key_down, resume_writer, received_releases;
static const struct timespec delay = {.tv_nsec = 1000000};

static bool hold_after_key_down(int fd, MlHeader header, const void *body) {
    bool sent = ml_send(fd, header, body);
    if (sent && header.kind == ML_KEY && (header.flags & 0x100)) {
        key_down = true;
        while (capture_pending ? !resume_writer : sheprdr_moonlight_status(disconnecting).phase == SHEPRDR_MOONLIGHT_READY)
            nanosleep(&delay, NULL);
    }
    return sent;
}

static void *record_keys(void *context) {
    int fd = *(int *)context;
    MlHeader header;
    MlStart start;
    CHECK(ml_read_header(fd, &header) && header.kind == ML_START);
    CHECK(ml_read_body(fd, &start, sizeof(start)));
    CHECK(ml_read_header(fd, &header) && header.kind == ML_KEY && header.flags == 0x100);
    CHECK(ml_read_header(fd, &header) && header.kind == ML_KEY && header.flags == 0 && header.value == 16);
    CHECK(ml_read_header(fd, &header) && header.kind == ML_BUTTON && header.flags == 0 && header.value == 1);
    CHECK(!ml_read_header(fd, &header));
    received_releases = true;
    close(fd);
    pthread_mutex_lock(&disconnecting->lock);
    finish(disconnecting, SHEPRDR_MOONLIGHT_STOPPED, 0);
    pthread_mutex_unlock(&disconnecting->lock);
    return NULL;
}

static void release_before_disconnect(bool defer_stop) {
    int pair[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    SheprdrMoonlightSession stream = {
        .lock = PTHREAD_MUTEX_INITIALIZER, .pending = PTHREAD_COND_INITIALIZER,
        .status.phase = SHEPRDR_MOONLIGHT_READY, .fd = pair[0],
    };
    disconnecting = &stream;
    capture_pending = defer_stop;
    key_down = resume_writer = received_releases = false;
    CHECK(pthread_create(&stream.reader, NULL, record_keys, &pair[1]) == 0);
    CHECK(pthread_create(&stream.writer, NULL, write_controls, &stream) == 0);
    CHECK(sheprdr_moonlight_key(&stream, 16, true, 0));
    while (!key_down) nanosleep(&delay, NULL);
    CHECK(sheprdr_moonlight_text(&stream, "stale", 5));
    CHECK(sheprdr_moonlight_key(&stream, 65, true, 0));
    CHECK(sheprdr_moonlight_key(&stream, 16, false, 0));
    CHECK(sheprdr_moonlight_button(&stream, 1, false));
    if (capture_pending) {
        // Swift disconnects while a screenshot still owns the native handle.
        sheprdr_moonlight_begin_stop(&stream);
        CHECK(sheprdr_moonlight_status(&stream).phase == SHEPRDR_MOONLIGHT_STOPPED);
        CHECK(!sheprdr_moonlight_text(&stream, "late", 4));
        resume_writer = true;
        while (!received_releases) nanosleep(&delay, NULL);
    }
    sheprdr_moonlight_stop(&stream);
    CHECK(received_releases);
    CHECK(pthread_cond_destroy(&stream.pending) == 0);
    CHECK(pthread_mutex_destroy(&stream.lock) == 0);
}

int main(void) {
    release_before_disconnect(false);
    release_before_disconnect(true);
    int pair[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    SheprdrMoonlightSession stream = {
        .lock = PTHREAD_MUTEX_INITIALIZER, .pending = PTHREAD_COND_INITIALIZER,
        .status = {.phase = SHEPRDR_MOONLIGHT_READY, .width = 1280, .height = 720},
        .generation = 17, .fd = pair[0], .needs_keyframe = true,
    };
    // A decoder that falls behind must recover from an IDR, never present
    // dependent frames after dropping their references.
    for (int i = 0; i < max_frames; i++) frame(&stream, pair[1], i, i == 0);
    CHECK(stream.count == max_frames);
    frame(&stream, pair[1], 30, false);
    frame(&stream, pair[1], 31, false);
    CHECK(stream.count == 0 && stream.bytes == 0 && sheprdr_moonlight_take_frame(&stream) == NULL);
    CHECK(stream.input_count == 1 && stream.controls[0].header.kind == ML_KEYFRAME);
    frame(&stream, pair[1], 32, true);
    SheprdrMoonlightFrame *recovered = sheprdr_moonlight_take_frame(&stream);
    CHECK(recovered && recovered->sequence == 32 && recovered->generation == 17);
    sheprdr_moonlight_frame_free(recovered);

    // Consecutive motion can collapse. A button or key transition is a barrier.
    for (int x = 0; x < 1000; x++) CHECK(sheprdr_moonlight_pointer(&stream, x, 2));
    CHECK(stream.input_count == 2 && stream.controls[1].header.value == 999);
    CHECK(sheprdr_moonlight_button(&stream, 1, true));
    CHECK(sheprdr_moonlight_pointer(&stream, 12, 34));
    CHECK(stream.input_count == 4 && stream.controls[1].header.value == 999);
    CHECK(!sheprdr_moonlight_text(&stream, "x", 1024 * 1024 + 1));
    for (size_t i = 4; i < max_controls; i++) CHECK(sheprdr_moonlight_key(&stream, 65, true, 0));
    CHECK(!sheprdr_moonlight_key(&stream, 65, false, 0));
    CHECK(stream.status.phase == SHEPRDR_MOONLIGHT_FAILED && stream.status.error_code == ENOBUFS);
    CHECK(!sheprdr_moonlight_button(&stream, 1, false));
    close(pair[0]);
    close(pair[1]);
    CHECK(pthread_cond_destroy(&stream.pending) == 0);
    CHECK(pthread_mutex_destroy(&stream.lock) == 0);
    return 0;
}
