#include "../moonlight_ipc.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

extern _Atomic unsigned int fixture_events;
extern void fixture_terminate(int code);

static void expect_silent_marker(int fd, uint64_t revision, bool hidden) {
    CHECK(ml_send(fd, (MlHeader){ML_KEY, 0, 0x77ff, 0x100}, NULL));
    MlHeader header;
    SheprdrMoonlightStatus status;
    CHECK(ml_read_header(fd, &header) && header.kind == ML_STATUS);
    CHECK(ml_read_body(fd, &status, header.size) && status.frame_revision == revision);
    if (hidden) return;
    CHECK(ml_read_header(fd, &header) && header.kind == ML_VIDEO && header.size == 4);
    uint8_t payload[4];
    CHECK(ml_read_body(fd, payload, sizeof(payload)) && header.value == 77);
}

static void *serve(void *argument) {
    int fd = *(int *)argument;
    CHECK(ml_serve(fd, 0) == 0);
    close(fd);
    return NULL;
}

static void exercise_helper(bool host_ends) {
    int pair[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    pthread_t helper;
    CHECK(pthread_create(&helper, NULL, serve, &pair[1]) == 0);
    const MlStart start = {
        .host = "desktop.example", .version = "7.1.431.0", .url = "rtsp://desktop.example:1",
        .width = 1920, .height = 1080, .fps = 60, .bitrate = 20000, .generation = 17,
        .key = {1}, .iv = {2},
    };
    const int fd = pair[0];
    CHECK(ml_send(fd, (MlHeader){ML_START, sizeof(start)}, &start));
    MlHeader header;
    SheprdrMoonlightStatus status;
    CHECK(ml_read_header(fd, &header) && header.kind == ML_STATUS);
    CHECK(ml_read_body(fd, &status, header.size));
    CHECK(status.phase == SHEPRDR_MOONLIGHT_READY && status.width == 1920 && status.height == 1080);
    CHECK(status.frame_revision == 1 && status.last_damage_ns > 0);
    CHECK(ml_read_header(fd, &header) && header.kind == ML_VIDEO);
    CHECK(header.value == (uint32_t)getpid() && header.flags == 1 && header.size == 4);
    uint8_t payload[4];
    CHECK(ml_read_body(fd, payload, sizeof(payload)) && payload[3] == 0x65);
    if (host_ends) {
        fixture_terminate(-103);
        CHECK(ml_read_header(fd, &header) && header.kind == ML_STATUS);
        CHECK(ml_read_body(fd, &status, header.size));
        CHECK(status.phase == SHEPRDR_MOONLIGHT_FAILED && status.error_code == -103);
        CHECK(!ml_read_header(fd, &header));
        // An input already dequeued by the writer must not see EPIPE before
        // the reader commits the host's non-retryable termination reason.
        for (int i = 0; i < 256; i++) {
            CHECK(ml_send(fd, (MlHeader){ML_KEY, 0, 123, 0x104}, NULL));
        }
        shutdown(fd, SHUT_WR);
        CHECK(pthread_join(helper, NULL) == 0);
        CHECK(fixture_events == 0);
        close(fd);
        return;
    }
    CHECK(ml_send(fd, (MlHeader){ML_KEY, 0, 123, 0x104}, NULL));
    CHECK(ml_send(fd, (MlHeader){ML_TEXT, 5}, "paste"));
    CHECK(ml_send(fd, (MlHeader){ML_POINTER, 0, 27, 14}, NULL));
    CHECK(ml_send(fd, (MlHeader){ML_BUTTON, 0, 2, 0}, NULL));
    CHECK(ml_send(fd, (MlHeader){ML_SCROLL, 0, (uint16_t)-7, 9}, NULL));
    expect_silent_marker(fd, 2, false);
    CHECK(ml_send(fd, (MlHeader){ML_AUDIO, 0, 1, 1}, NULL));
    CHECK(ml_send(fd, (MlHeader){ML_PAUSE, 0, 1}, NULL));
    expect_silent_marker(fd, 3, true);
    CHECK(ml_send(fd, (MlHeader){ML_AUDIO, 0, 0, 2}, NULL));
    CHECK(ml_send(fd, (MlHeader){ML_PAUSE, 0, 0}, NULL));
    expect_silent_marker(fd, 4, false);
    CHECK(ml_send(fd, (MlHeader){ML_KEYFRAME}, NULL));
    CHECK(shutdown(fd, SHUT_WR) == 0);
    CHECK(pthread_join(helper, NULL) == 0);
    CHECK(fixture_events == 127);
    close(fd);
}

int main(void) {
    exercise_helper(true);
    exercise_helper(false);
    return 0;
}
