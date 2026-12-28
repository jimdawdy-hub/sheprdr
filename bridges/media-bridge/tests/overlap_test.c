#include "sheprdr_media.h"

#include <string.h>
#undef NDEBUG
#include <assert.h>

static SheprdrMediaSession *office;
static uint64_t mic;
static uint8_t frame[1280 * 720 * 3 / 2];
static int16_t sound[480] = {42};

// Inject a microphone callback during each camera copy without depending on scheduler timing.
static void *copy_with_audio(void *dst, const void *src, size_t size) {
    if (size == sizeof(frame))
        assert(sheprdr_media_submit(office, SHEPRDR_MICROPHONE, mic, sound, sizeof(sound), 10));
    return memcpy(dst, src, size);
}

#define memcpy copy_with_audio
#include "../media.c"
#undef memcpy

int main(void) {
    SheprdrMedia *media = sheprdr_media_create();
    office = sheprdr_media_connect(media, "office", 1);
    SheprdrMediaSession *home = sheprdr_media_connect(media, "home", 2);
    uint64_t a = sheprdr_media_request(office, SHEPRDR_MICROPHONE, 7);
    uint64_t b = sheprdr_media_request(home, SHEPRDR_CAMERA, 8);
    assert(sheprdr_media_permission(office, SHEPRDR_MICROPHONE, a, true));
    assert(sheprdr_media_permission(home, SHEPRDR_CAMERA, b, true));
    assert(sheprdr_media_guest_open(office, SHEPRDR_MICROPHONE));
    assert(sheprdr_media_guest_open(home, SHEPRDR_CAMERA));
    mic = sheprdr_media_status(office, SHEPRDR_MICROPHONE).capture;
    uint64_t camera = sheprdr_media_status(home, SHEPRDR_CAMERA).capture;
    int16_t received[480];
    assert(sheprdr_media_submit(home, SHEPRDR_CAMERA, camera, frame, sizeof(frame), 10));
    assert(sheprdr_media_take(office, SHEPRDR_MICROPHONE, mic, received, sizeof(received), 11) == sizeof(sound));
    assert(!memcmp(received, sound, sizeof(sound)));
    sound[0] = 84;
    assert(sheprdr_media_take(home, SHEPRDR_CAMERA, camera, frame, sizeof(frame), 11) == sizeof(frame));
    assert(sheprdr_media_take(office, SHEPRDR_MICROPHONE, mic, received, sizeof(received), 12) == sizeof(sound));
    assert(!memcmp(received, sound, sizeof(sound)));
    sheprdr_media_session_destroy(home);
    sheprdr_media_session_destroy(office);
    sheprdr_media_destroy(media);
    return 0;
}
