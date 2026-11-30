#define _POSIX_C_SOURCE 200809L
#include "sheprdr_moonlight.h"

#include <stdio.h>
#include <stdlib.h>

#define CHECK(condition)                                                        \
    do {                                                                        \
        if (!(condition)) {                                                     \
            fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
            exit(1);                                                            \
        }                                                                       \
    } while (0)

static void test_interrupted_connection_has_no_frames_or_input(void) {
    // No guest is contacted. The unused local control port cannot establish
    // a Sunshine stream, and teardown owns the library's global connection.
    const uint8_t key[16] = {1};
    const uint8_t iv[16] = {2};
    const SheprdrMoonlightOptions options = {
        .host = "127.0.0.1", .app_version = "7.1.431.0", .gfe_version = "3.23.0.74",
        .rtsp_url = "rtsp://127.0.0.1:1", .width = 1280, .height = 800,
        .fps = 30, .bitrate = 10000, .generation = 1, .key = key, .iv = iv,
    };
    SheprdrMoonlightSession *stream = sheprdr_moonlight_start(&options);
    CHECK(stream != NULL);
    CHECK(!sheprdr_moonlight_key(stream, 0x41, true, 0));
    CHECK(!sheprdr_moonlight_text(stream, "test", 4));
    CHECK(sheprdr_moonlight_take_frame(stream) == NULL);
    sheprdr_moonlight_stop(stream);
    CHECK(sheprdr_moonlight_status(stream).phase == SHEPRDR_MOONLIGHT_STOPPED);
    CHECK(!sheprdr_moonlight_text(stream, "text", 4));
    CHECK(sheprdr_moonlight_take_frame(stream) == NULL);
    sheprdr_moonlight_destroy(stream);

    stream = sheprdr_moonlight_start(&options);
    CHECK(stream != NULL);
    sheprdr_moonlight_destroy(stream);
}

static void test_invalid_options_never_start_a_stream(void) {
    const uint8_t key[16] = {1};
    const uint8_t iv[16] = {2};
    SheprdrMoonlightOptions options = {
        .host = "127.0.0.1", .app_version = "7.1.431.0", .rtsp_url = NULL,
        .width = 1280, .height = 800, .fps = 30, .bitrate = 10000,
        .generation = 1, .key = key, .iv = iv,
    };
    CHECK(sheprdr_moonlight_start(&options) == NULL);
    options.rtsp_url = "rtsp://127.0.0.1:1";
    options.generation = 0;
    CHECK(sheprdr_moonlight_start(&options) == NULL);
}

int main(void) {
    test_interrupted_connection_has_no_frames_or_input();
    test_invalid_options_never_start_a_stream();
    return 0;
}
