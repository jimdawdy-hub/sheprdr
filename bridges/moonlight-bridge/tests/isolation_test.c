#include "sheprdr_moonlight.h"
#include "../moonlight_ipc.h"
#include <Limelight.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

static SheprdrMoonlightSession *start(uint64_t generation) {
    const uint8_t key[16] = {1}, iv[16] = {2};
    const SheprdrMoonlightOptions options = {
        .host = "127.0.0.1", .app_version = "7.1.431.0", .rtsp_url = "rtsp://127.0.0.1:1",
        .width = 1920, .height = 1080, .fps = 60, .bitrate = 20000,
        .generation = generation, .key = key, .iv = iv,
    };
    return sheprdr_moonlight_start(&options);
}

static pid_t first_frame(SheprdrMoonlightSession *stream, uint64_t generation) {
    SheprdrMoonlightFrame *frame = NULL;
    const struct timespec pause = {.tv_nsec = 1000000};
    for (int i = 0; i < 3000 && !frame; i++) {
        frame = sheprdr_moonlight_take_frame(stream);
        if (!frame) nanosleep(&pause, NULL);
    }
    CHECK(frame != NULL);
    CHECK(sheprdr_moonlight_frame_generation(frame) == generation);
    CHECK(sheprdr_moonlight_frame_size(frame) == 4 && sheprdr_moonlight_frame_data(frame)[3] == 0x65);
    pid_t pid = (pid_t)sheprdr_moonlight_frame_sequence(frame);
    sheprdr_moonlight_frame_free(frame);
    CHECK(pid > 1 && pid != getpid() && waitpid(pid, NULL, WNOHANG) == 0);
    const SheprdrMoonlightStatus status = sheprdr_moonlight_status(stream);
    CHECK(status.phase == SHEPRDR_MOONLIGHT_READY && status.frame_revision == 1 && status.last_damage_ns > 0);
    return pid;
}

static void simultaneous(void) {
    SheprdrMoonlightSession *first = start(11), *second = start(22);
    CHECK(first && second);
    pid_t a = first_frame(first, 11);
    pid_t b = first_frame(second, 22);
    CHECK(a != b);
    sheprdr_moonlight_destroy(first);
    CHECK(waitpid(a, NULL, WNOHANG) == -1 && errno == ECHILD);
    CHECK(sheprdr_moonlight_status(second).phase == SHEPRDR_MOONLIGHT_READY);
    CHECK(sheprdr_moonlight_key(second, 123, true, 4));
    CHECK(sheprdr_moonlight_text(second, "paste", 5));
    CHECK(sheprdr_moonlight_pointer(second, 27, 14));
    CHECK(!sheprdr_moonlight_pointer(second, 1920, 14));
    CHECK(sheprdr_moonlight_button(second, 2, false));
    CHECK(sheprdr_moonlight_scroll(second, -7, 9));
    sheprdr_moonlight_set_video_paused(second, true);
    sheprdr_moonlight_set_video_paused(second, false);
    sheprdr_moonlight_request_keyframe(second);
    sheprdr_moonlight_destroy(second);
    CHECK(waitpid(b, NULL, WNOHANG) == -1 && errno == ECHILD);
}

static void crash_and_replace(void) {
    SheprdrMoonlightSession *first = start(10), *other = start(20);
    CHECK(first && other);
    pid_t pid = first_frame(first, 10);
    first_frame(other, 20);
    // The fixture frame carried its own PID, verified above with waitpid.
    CHECK(kill(pid, SIGKILL) == 0);
    const struct timespec pause = {.tv_nsec = 1000000};
    for (int i = 0; i < 2000 && sheprdr_moonlight_status(first).phase == SHEPRDR_MOONLIGHT_READY; i++) {
        nanosleep(&pause, NULL);
    }
    CHECK(sheprdr_moonlight_status(first).phase == SHEPRDR_MOONLIGHT_FAILED);
    CHECK(sheprdr_moonlight_status(first).error_code == EPIPE);
    CHECK(!sheprdr_moonlight_key(first, 1, true, 0));
    SheprdrMoonlightSession *replacement = start(11);
    CHECK(replacement && first_frame(replacement, 11) != pid);
    CHECK(sheprdr_moonlight_status(other).phase == SHEPRDR_MOONLIGHT_READY);
    sheprdr_moonlight_destroy(first);
    sheprdr_moonlight_destroy(other);
    sheprdr_moonlight_destroy(replacement);
}

static void audio_received(void *context, const int16_t *samples, size_t count) {
    _Atomic unsigned int *blocks = context;
    CHECK(samples && count == 240 * 2);
    bool audible = false;
    for (size_t i = 0; i < count; i++) if (samples[i]) audible = true;
    CHECK(audible);
    atomic_fetch_add(blocks, 1);
}

static void test_audio_pulse(SheprdrMoonlightSession *stream) {
    // The fixture produces an Opus block followed by a video marker.
    CHECK(sheprdr_moonlight_key(stream, 0x77ff, true, 0));
    const struct timespec pause = {.tv_nsec = 1000000};
    for (int i = 0; i < 2000; i++) {
        SheprdrMoonlightFrame *frame = sheprdr_moonlight_take_frame(stream);
        if (frame) {
            CHECK(sheprdr_moonlight_frame_sequence(frame) == 77);
            sheprdr_moonlight_frame_free(frame);
            return;
        }
        nanosleep(&pause, NULL);
    }
    CHECK(!"missing audio marker");
}

static void optional_audio(void) {
    _Atomic unsigned int blocks = 0;
    SheprdrMoonlightSession *stream = start(31);
    CHECK(stream);
    first_frame(stream, 31);
    test_audio_pulse(stream);
    CHECK(blocks == 0);
    sheprdr_moonlight_set_audio(stream, audio_received, &blocks);
    test_audio_pulse(stream);
    CHECK(blocks == 1);
    sheprdr_moonlight_set_audio(stream, NULL, NULL);
    test_audio_pulse(stream);
    CHECK(blocks == 1);
    sheprdr_moonlight_set_audio(stream, audio_received, &blocks);
    test_audio_pulse(stream);
    CHECK(blocks == 2);
    sheprdr_moonlight_destroy(stream);
}

static int descriptor_count(void) {
    int count = 0;
    for (int fd = 0; fd < 256; fd++) if (fcntl(fd, F_GETFD) >= 0) count++;
    return count;
}

static void parent_disappears(bool stuck) {
    pid_t child;
    int fd = ml_spawn(&child);
    CHECK(fd >= 0 && (fcntl(fd, F_GETFD) & FD_CLOEXEC));
    MlStart start = {
        .host = "127.0.0.1", .version = "7.1.431.0", .url = "rtsp://127.0.0.1:1",
        .width = 1920, .height = 1080, .fps = 60, .bitrate = stuck ? 22222 : 20000, .generation = 6,
        .key = {1}, .iv = {2},
    };
    CHECK(ml_send(fd, (MlHeader){ML_START, sizeof(start)}, &start));
    MlHeader header;
    SheprdrMoonlightStatus status;
    CHECK(ml_read_header(fd, &header) && header.kind == ML_STATUS);
    CHECK(ml_read_body(fd, &status, header.size) && status.phase == SHEPRDR_MOONLIGHT_READY);
    close(fd); // Abrupt app exit closes the socket without a disconnect message.
    int result;
    const struct timespec pause = {.tv_nsec = 10000000};
    for (int i = 0; i < 300; i++) {
        pid_t ended = waitpid(child, &result, WNOHANG);
        CHECK(ended >= 0);
        if (ended == child) {
            CHECK(stuck || (WIFEXITED(result) && WEXITSTATUS(result) == 0));
            return;
        }
        nanosleep(&pause, NULL);
    }
    CHECK(kill(child, SIGKILL) == 0 && waitpid(child, NULL, 0) == child);
    CHECK(!"helper failed to exit after its parent disappeared");
}

int main(int argc, char **argv) {
    CHECK(strcmp(sheprdr_moonlight_launch_parameters(), LiGetLaunchUrlQueryParameters()) == 0);
    const int before = descriptor_count();
    if (argc == 2 && !strcmp(argv[1], "missing")) {
        for (int i = 1; i <= 8; i++) {
            CHECK(start(i) == NULL);
            CHECK(waitpid(-1, NULL, WNOHANG) == -1 && errno == ECHILD);
        }
    } else if (argc == 2 && !strcmp(argv[1], "audio")) {
        optional_audio();
    } else {
        CHECK(setenv("SHEPRDR_TEST_PARENT_ONLY", "sentinel", 1) == 0);
        int source = open("/dev/null", O_RDONLY);
        CHECK(source >= 0 && fcntl(source, F_DUPFD, 200) == 200);
        close(source);
        simultaneous();
        crash_and_replace();
        parent_disappears(false);
        parent_disappears(true);
        close(200);
    }
    CHECK(descriptor_count() == before);
    CHECK(waitpid(-1, NULL, WNOHANG) == -1 && errno == ECHILD);
    return 0;
}
