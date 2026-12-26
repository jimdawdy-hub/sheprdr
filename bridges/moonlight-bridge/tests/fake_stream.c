// Link the real transport worker against a local, deterministic Sunshine peer.
#define LiStartConnection fake_start
#define LiStopConnection fake_stop
#define LiSendKeyboardEvent fake_key
#define LiSendUtf8TextEvent fake_text
#define LiSendMousePositionEvent fake_move
#define LiSendMouseButtonEvent fake_button
#define LiSendHighResScrollEvent fake_scroll
#define LiSendHighResHScrollEvent fake_hscroll
#define LiRequestIdrFrame fake_idr
#include "../moonlight_session.c"
#include <fcntl.h>
#include <unistd.h>

_Atomic unsigned int fixture_events;
static DecoderRendererSubmitDecodeUnit submit;
static bool stuck_stop;

int fake_start(PSERVER_INFORMATION server, PSTREAM_CONFIGURATION config,
               PCONNECTION_LISTENER_CALLBACKS listener, PDECODER_RENDERER_CALLBACKS video,
               PAUDIO_RENDERER_CALLBACKS audio, void *video_context, int video_flags,
               void *audio_context, int audio_flags) {
    (void)listener; (void)audio; (void)audio_context; (void)audio_flags;
    if (config->remoteInputAesKey[0] != 1 || config->remoteInputAesIv[0] != 2 ||
        (strcmp(server->address, "desktop.example") && strcmp(server->address, "127.0.0.1"))) return -1;
#ifdef __APPLE__
    if (!strcmp(server->address, "127.0.0.1") &&
        (getenv("SHEPRDR_TEST_PARENT_ONLY") || fcntl(200, F_GETFD) != -1 || errno != EBADF)) return -1;
#endif
    if (video->setup(VIDEO_FORMAT_H264, config->width, config->height, config->fps, video_context, video_flags)) return -1;
    submit = video->submitDecodeUnit;
    stuck_stop = config->bitrate == 22222;
    char bytes[] = {0, 0, 1, 0x65};
    LENTRY entry = {.data = bytes, .length = sizeof(bytes)};
    DECODE_UNIT unit = {.fullLength = sizeof(bytes), .bufferList = &entry,
        .frameType = FRAME_TYPE_IDR, .frameNumber = getpid()};
    return submit(&unit);
}

void fake_stop(void) {
    if (stuck_stop) for (;;) pause();
}
int fake_key(short key, char action, char modifiers) {
    if (key == 123 && action == KEY_ACTION_DOWN && modifiers == 4) fixture_events |= 1;
    return 0;
}
int fake_text(const char *text, unsigned int size) {
    if (size == 5 && memcmp(text, "paste", size) == 0) fixture_events |= 2;
    return 0;
}
int fake_move(short x, short y, short width, short height) {
    if (x == 27 && y == 14 && width == 1920 && height == 1080) fixture_events |= 4;
    return 0;
}
int fake_button(char action, int button) {
    if (action == BUTTON_ACTION_RELEASE && button == 2) fixture_events |= 8;
    return 0;
}
int fake_scroll(short delta) { if (delta == -7) fixture_events |= 16; return 0; }
int fake_hscroll(short delta) { if (delta == 9) fixture_events |= 32; return 0; }
void fake_idr(void) { fixture_events |= 64; }
