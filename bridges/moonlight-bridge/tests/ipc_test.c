#include "../moonlight_ipc.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

static void test_socket_frames(void) {
    int pair[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    const uint8_t bytes[] = {0, 0, 1, 0x65};
    const MlHeader video = {.kind = ML_VIDEO, .size = sizeof(bytes), .value = 789, .flags = 1};
    CHECK(ml_send(pair[0], video, bytes));
    MlHeader header;
    uint8_t payload[sizeof(bytes)];
    CHECK(ml_read_header(pair[1], &header));
    CHECK(header.kind == ML_VIDEO && header.size == sizeof(bytes) && header.value == 789 && header.flags == 1);
    CHECK(ml_read_body(pair[1], payload, header.size) && memcmp(bytes, payload, sizeof(bytes)) == 0);

    // Bad lengths and control arguments must fail before reading or allocating a payload.
    const MlHeader invalid[] = {
        {.kind = ML_VIDEO, .size = 0}, {.kind = ML_VIDEO, .size = 8 * 1024 * 1024 + 1},
        {.kind = ML_TEXT, .size = UINT32_MAX}, {.kind = ML_KEY, .value = 65536},
        {.kind = ML_PAUSE, .value = 2}, {.kind = ML_BUTTON, .size = 1},
        {.kind = ML_AUDIO, .value = 1, .flags = 0}, {.kind = ML_PCM, .size = 3, .value = 1},
        {.kind = ML_PCM, .size = UINT32_MAX - 3, .value = 1},
        {.kind = ML_STATUS, .size = 1}, {.kind = ML_START, .size = 1}, {.kind = UINT32_MAX},
    };
    for (size_t i = 0; i < sizeof(invalid) / sizeof(*invalid); i++) {
        CHECK(!ml_send(pair[0], invalid[i], NULL));
        CHECK(write(pair[0], &invalid[i], sizeof(header)) == sizeof(header));
        CHECK(!ml_read_header(pair[1], &header));
    }

    CHECK(write(pair[0], &video, sizeof(video)) == sizeof(video));
    CHECK(write(pair[0], bytes, 1) == 1);
    close(pair[0]);
    CHECK(ml_read_header(pair[1], &header));
    CHECK(!ml_read_body(pair[1], payload, header.size));
    CHECK(!ml_send(pair[1], video, bytes)); // No SIGPIPE on a closed peer.
    close(pair[1]);
}

static void *send_large_frame(void *context) {
    int fd = *(int *)context;
    const uint32_t size = 1024 * 1024;
    uint8_t *bytes = malloc(size);
    CHECK(bytes != NULL);
    for (uint32_t i = 0; i < size; i++) bytes[i] = (uint8_t)i;
    CHECK(ml_send(fd, (MlHeader){ML_VIDEO, size, 456, 0}, bytes));
    CHECK(ml_send(fd, (MlHeader){ML_KEYFRAME}, NULL));
    close(fd);
    free(bytes);
    return NULL;
}

static void test_fragmented_access_unit(void) {
    int pair[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    const int capacity = 4096;
    CHECK(setsockopt(pair[0], SOL_SOCKET, SO_SNDBUF, &capacity, sizeof(capacity)) == 0);
    pthread_t sender;
    CHECK(pthread_create(&sender, NULL, send_large_frame, &pair[0]) == 0);
    MlHeader header;
    CHECK(ml_read_header(pair[1], &header) && header.kind == ML_VIDEO && header.value == 456);
    CHECK(header.size == 1024 * 1024);
    uint8_t *bytes = malloc(header.size);
    CHECK(bytes && ml_read_body(pair[1], bytes, header.size));
    for (uint32_t i = 0; i < header.size; i++) CHECK(bytes[i] == (uint8_t)i);
    free(bytes);
    CHECK(ml_read_header(pair[1], &header) && header.kind == ML_KEYFRAME);
    CHECK(!ml_read_header(pair[1], &header));
    close(pair[1]);
    CHECK(pthread_join(sender, NULL) == 0);
}

static void test_start_is_bounded_and_pointer_free(void) {
    const uint8_t key[16] = {1}, iv[16] = {2};
    char host[sizeof(((MlStart *)0)->host) + 1] = "desktop.example";
    SheprdrMoonlightOptions options = {
        .host = host, .app_version = "7.1.431.0", .rtsp_url = "rtsp://desktop.example:1",
        .server_codec_modes = 42, .width = 1920, .height = 1080, .fps = 60,
        .bitrate = 20000, .generation = 11, .key = key, .iv = iv,
    };
    MlStart start;
    CHECK(ml_pack_start(&options, &start));
    host[0] = 'x';
    SheprdrMoonlightOptions received;
    CHECK(ml_unpack_start(&start, &received));
    CHECK(strcmp(received.host, "desktop.example") == 0 && received.gfe_version == NULL);
    CHECK(received.key != key && received.key[0] == 1 && received.iv[0] == 2);
    CHECK(received.width == 1920 && received.height == 1080 && received.fps == 60);
    CHECK(received.server_codec_modes == 42 && received.bitrate == 20000 && received.generation == 11);
    memset(start.url, 'x', sizeof(start.url));
    CHECK(!ml_unpack_start(&start, &received));
    options.gfe_version = "3.23.0.74";
    CHECK(ml_pack_start(&options, &start) && ml_unpack_start(&start, &received));
    CHECK(strcmp(received.gfe_version, options.gfe_version) == 0);
    memset(host, 'h', sizeof(host) - 1);
    CHECK(!ml_pack_start(&options, &start));
    CHECK(!ml_pack_start(NULL, &start));
    options.host = NULL;
    CHECK(!ml_pack_start(&options, &start));
}

int main(void) {
    test_socket_frames();
    test_fragmented_access_unit();
    test_start_is_bounded_and_pointer_free();
    return 0;
}
