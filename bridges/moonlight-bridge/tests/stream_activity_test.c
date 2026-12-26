// Exercise the private decoder callback without starting a real connection.
#include "../moonlight_session.c"
#include <stdio.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        return 1; \
    } \
} while (0)

int main(void) {
    SheprdrMoonlightSession stream = {
        .lock = PTHREAD_MUTEX_INITIALIZER, .status.phase = SHEPRDR_MOONLIGHT_READY, .generation = 7,
    };
    atomic_store(&active_stream, &stream);
    sheprdr_moonlight_set_video_paused(&stream, true);
    char bytes[] = {0, 0, 1, 0x41};
    LENTRY entry = {.data = bytes, .length = sizeof(bytes)};
    DECODE_UNIT unit = {.fullLength = sizeof(bytes), .bufferList = &entry, .frameType = FRAME_TYPE_PFRAME};
    CHECK(video_frame(&unit) == DR_OK);
    const SheprdrMoonlightStatus first = sheprdr_moonlight_status(&stream);
    CHECK(first.frame_revision == 1 && first.last_damage_ns > 0);
    CHECK(sheprdr_moonlight_take_frame(&stream) == NULL);

    unit.frameHostProcessingLatency = 12;
    CHECK(video_frame(&unit) == DR_OK);
    const SheprdrMoonlightStatus changed = sheprdr_moonlight_status(&stream);
    CHECK(changed.frame_revision == 2 && changed.last_damage_ns >= first.last_damage_ns);
    unit.frameHostProcessingLatency = 0;
    CHECK(video_frame(&unit) == DR_OK);
    const SheprdrMoonlightStatus repeated = sheprdr_moonlight_status(&stream);
    CHECK(repeated.frame_revision == 3 && repeated.last_damage_ns == changed.last_damage_ns);
    CHECK(stream.frames_count == 0 && stream.queued_bytes == 0);

    stream.video_paused = false;
    unit.frameHostProcessingLatency = 20;
    unit.frameType = FRAME_TYPE_IDR;
    CHECK(video_frame(&unit) == DR_OK);
    CHECK(sheprdr_moonlight_status(&stream).frame_revision == 4);
    SheprdrMoonlightFrame *frame = sheprdr_moonlight_take_frame(&stream);
    CHECK(frame && sheprdr_moonlight_frame_generation(frame) == 7);
    sheprdr_moonlight_frame_free(frame);
    stream.stopping = true;
    CHECK(video_frame(&unit) == DR_OK);
    CHECK(sheprdr_moonlight_status(&stream).frame_revision == 4);
    atomic_store(&active_stream, NULL);
    pthread_mutex_destroy(&stream.lock);
    return 0;
}
