// Drive the actual worker and listener without opening a network connection.
#define LiStartConnection fake_start
#define LiStopConnection fake_stop
#include "../moonlight_session.c"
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

int fake_start(PSERVER_INFORMATION server, PSTREAM_CONFIGURATION config,
               PCONNECTION_LISTENER_CALLBACKS listener, PDECODER_RENDERER_CALLBACKS video,
               PAUDIO_RENDERER_CALLBACKS audio, void *video_context, int video_flags,
               void *audio_context, int audio_flags) {
    (void)server; (void)config; (void)video; (void)audio;
    (void)video_context; (void)video_flags; (void)audio_context; (void)audio_flags;
    terminate = listener->connectionTerminated;
    return start_result;
}

void fake_stop(void) {}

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

int main(void) {
    const SheprdrMoonlightStatus lost = run_stream(0, -1);
    CHECK(lost.phase == SHEPRDR_MOONLIGHT_FAILED && lost.error_code == ECONNRESET);
    const SheprdrMoonlightStatus rejected = run_stream(-1, 0);
    CHECK(rejected.phase == SHEPRDR_MOONLIGHT_FAILED && rejected.error_code == -1);
    const SheprdrMoonlightStatus graceful = run_stream(0, 0);
    CHECK(graceful.phase == SHEPRDR_MOONLIGHT_STOPPED && graceful.error_code == 0);
    return 0;
}
