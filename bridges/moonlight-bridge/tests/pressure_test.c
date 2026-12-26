// Hold the writer still to exercise the actual bounded queues deterministically.
#include "../moonlight_client.c"
#include <stdio.h>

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

int main(void) {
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
