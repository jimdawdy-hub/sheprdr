#include "sheprdr_media.h"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <pthread.h>

static void guest_needs_permission(SheprdrMediaSession *office) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    uint64_t open = sheprdr_media_guest_open_microphone(office, 48000, 480);
    assert(open);
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_OFF);
    uint64_t grant = sheprdr_media_request(office, mic, 7);
    assert(grant);
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_WAITING);
    assert(!sheprdr_media_status(office, mic).capture);
    assert(sheprdr_media_permission(office, mic, grant, false));
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_OFF);
    assert(!sheprdr_media_permission(office, mic, grant, true));

    grant = sheprdr_media_request(office, mic, 7);
    assert(sheprdr_media_permission(office, mic, grant, true));
    SheprdrMediaStatus live = sheprdr_media_status(office, mic);
    assert(live.state == SHEPRDR_MEDIA_CAPTURING && live.device == 7 && live.capture);
    assert(sheprdr_media_guest_close(office, mic, open));
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_READY);
    assert(!sheprdr_media_status(office, mic).capture);
    uint64_t next = sheprdr_media_guest_open_microphone(office, 48000, 480);
    assert(next && next != open);
    assert(!sheprdr_media_guest_close(office, mic, open));
    SheprdrMediaStatus resumed = sheprdr_media_status(office, mic);
    assert(resumed.grant == grant && resumed.capture && resumed.capture != live.capture);
    assert(sheprdr_media_stop(office, mic, grant));
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_OFF);
    assert(sheprdr_media_guest_close(office, mic, next));
}

static void demand_cannot_answer_prompt(SheprdrMediaSession *office) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    uint64_t grant = sheprdr_media_request(office, mic, 7);
    uint64_t open = sheprdr_media_guest_open_microphone(office, 48000, 480);
    assert(grant && open);
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_WAITING);
    assert(!sheprdr_media_status(office, mic).capture);
    assert(sheprdr_media_guest_close(office, mic, open));
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_WAITING);
    assert(sheprdr_media_permission(office, mic, grant, true));
    assert(!sheprdr_media_permission(office, mic, grant, true));
    assert(sheprdr_media_status(office, mic).state == SHEPRDR_MEDIA_READY);
    assert(sheprdr_media_stop(office, mic, grant));
}

static void move_requires_stop(SheprdrMediaSession *office, SheprdrMediaSession *home) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE, camera = SHEPRDR_CAMERA;
    uint64_t office_mic = sheprdr_media_request(office, mic, 7);
    uint64_t home_camera = sheprdr_media_request(home, camera, 8);
    assert(office_mic && home_camera);
    assert(!sheprdr_media_permission(home, mic, office_mic, true));
    assert(!sheprdr_media_permission(home, camera, office_mic, true));
    assert(sheprdr_media_permission(office, mic, office_mic, true));
    assert(sheprdr_media_permission(home, camera, home_camera, true));
    uint64_t office_open = sheprdr_media_guest_open_microphone(office, 48000, 480);
    uint64_t home_open = sheprdr_media_guest_open_microphone(home, 48000, 480);
    uint64_t camera_open = sheprdr_media_guest_open_camera(home, home_camera);
    assert(office_open && home_open && camera_open);
    uint64_t live = sheprdr_media_status(office, mic).capture;
    assert(live && sheprdr_media_status(home, camera).capture);
    assert(!sheprdr_media_request(home, mic, 7));
    assert(!sheprdr_media_stop(home, mic, office_mic));
    assert(sheprdr_media_status(office, mic).capture == live);
    assert(sheprdr_media_status(home, mic).state == SHEPRDR_MEDIA_OFF);
    assert(sheprdr_media_stop(office, mic, office_mic));
    uint64_t moved = sheprdr_media_request(home, mic, 7);
    assert(moved && sheprdr_media_permission(home, mic, moved, true));
    assert(!sheprdr_media_status(office, mic).capture);
    assert(sheprdr_media_status(home, mic).capture);
    assert(sheprdr_media_stop(home, mic, moved));
    assert(sheprdr_media_status(home, camera).capture);
    assert(sheprdr_media_stop(home, camera, home_camera));
    assert(!sheprdr_media_guest_close(home, camera, camera_open));
    assert(sheprdr_media_guest_close(home, mic, home_open));
    assert(sheprdr_media_guest_close(office, mic, office_open));
}

static void stop_invalidates_samples(SheprdrMedia *media, SheprdrMediaSession *office,
                                     SheprdrMediaSession *home) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE, camera = SHEPRDR_CAMERA;
    uint64_t pending = sheprdr_media_request(office, mic, 21);
    uint64_t grant = sheprdr_media_request(home, camera, 22);
    assert(pending && grant);
    assert(!sheprdr_media_guest_open_camera(home, grant));
    assert(sheprdr_media_permission(home, camera, grant, true));
    assert(!sheprdr_media_guest_open_camera(office, grant));
    assert(!sheprdr_media_guest_open_camera(home, 0));
    assert(sheprdr_media_guest_open_camera(home, grant));
    uint64_t capture = sheprdr_media_status(home, camera).capture;
    assert(capture);
    uint8_t frame = 42, received = 0;
    assert(!sheprdr_media_submit(office, mic, 0, &frame, 1, 100));
    assert(!sheprdr_media_submit(office, camera, capture, &frame, 1, 100));
    assert(sheprdr_media_submit(home, camera, capture, &frame, 1, 100));
    assert(!sheprdr_media_take(office, camera, capture, &received, 1, 101));
    assert(received == 0);
    sheprdr_media_stop_all(media);
    assert(!sheprdr_media_permission(office, mic, pending, true));
    assert(!sheprdr_media_submit(home, camera, capture, &frame, 1, 101));
    assert(!sheprdr_media_take(home, camera, capture, &received, 1, 101));
    assert(sheprdr_media_status(home, camera).state == SHEPRDR_MEDIA_OFF);
    uint64_t again = sheprdr_media_request(home, camera, 22);
    assert(sheprdr_media_permission(home, camera, again, true));
    assert(sheprdr_media_status(home, camera).state == SHEPRDR_MEDIA_READY);
    assert(!sheprdr_media_guest_open_camera(home, grant));
    assert(sheprdr_media_guest_open_camera(home, again));
    uint64_t fresh = sheprdr_media_status(home, camera).capture;
    assert(fresh && fresh != capture);
    assert(!sheprdr_media_stop(home, camera, grant));
    assert(!sheprdr_media_submit(home, camera, capture, &frame, 1, 102));
    assert(!sheprdr_media_take(home, camera, fresh, &received, 1, 102));
    assert(sheprdr_media_submit(home, camera, fresh, &frame, 1, 103));
    sheprdr_media_disconnect(home);
    assert(!sheprdr_media_take(home, camera, fresh, &received, 1, 104));
    assert(!sheprdr_media_request(home, camera, 22));
    assert(received == 0);
}

static void microphone_preserves_order(SheprdrMediaSession *office) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    uint64_t grant = sheprdr_media_request(office, mic, 7);
    assert(sheprdr_media_permission(office, mic, grant, true));
    uint64_t open = sheprdr_media_guest_open_microphone(office, 16000, 1);
    assert(open);
    uint64_t capture = sheprdr_media_status(office, mic).capture;
    assert(capture);
    int16_t old = 123, next = -456, output = 0;
    assert(!sheprdr_media_submit(office, mic, capture, &old, SIZE_MAX, 50));
    assert(sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 100));
    assert(sheprdr_media_submit(office, mic, capture, &next, sizeof(next), 120));
    assert(!sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 110));
    assert(sheprdr_media_take(office, mic, capture, &output, sizeof(output), 121) == sizeof(old));
    assert(output == old);
    assert(sheprdr_media_take(office, mic, capture, &output, sizeof(output), 121) == sizeof(next));
    assert(output == next);
    assert(!sheprdr_media_take(office, mic, capture, &output, sizeof(output), 122));
    assert(sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 140));
    assert(!sheprdr_media_take(office, mic, capture, &output, sizeof(output), 240));
    assert(output == next);
    assert(sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 300));
    assert(sheprdr_media_guest_close(office, mic, open));
    open = sheprdr_media_guest_open_microphone(office, 16000, 1);
    uint64_t resumed = sheprdr_media_status(office, mic).capture;
    assert(resumed && resumed != capture);
    assert(!sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 301));
    assert(!sheprdr_media_take(office, mic, resumed, &output, sizeof(output), 301));
    assert(sheprdr_media_submit(office, mic, resumed, &old, sizeof(old), 310));
    assert(!sheprdr_media_take(office, mic, capture, &output, sizeof(output), 311));
    assert(!sheprdr_media_take(office, mic, resumed, &output, sizeof(output), 309));
    assert(!sheprdr_media_take(office, mic, resumed, &output, 1, 311));
    assert(sheprdr_media_take(office, mic, resumed, &output, sizeof(output), 312) == sizeof(old));
    assert(output == old);
    assert(sheprdr_media_guest_close(office, mic, open));
    assert(sheprdr_media_stop(office, mic, grant));
}

static void xrdp_keeps_the_partial_packet_across_large_callbacks(SheprdrMediaSession *office) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    uint64_t open = sheprdr_media_guest_open_microphone(office, 44100, 2048);
    uint64_t grant = sheprdr_media_request(office, mic, 7);
    assert(open && sheprdr_media_permission(office, mic, grant, true));
    uint64_t capture = sheprdr_media_status(office, mic).capture;
    // Two 4096-frame callbacks at 48 kHz after conversion to 44.1 kHz.
    int16_t samples[3763 * 2], packet[2048];
    for (int i = 0; i < 3763 * 2; ++i) samples[i] = i;
    assert(sheprdr_media_submit(office, mic, capture, samples, sizeof(samples) / 2, 100));
    assert(sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 101) == sizeof(packet));
    assert(sheprdr_media_submit(office, mic, capture, samples + 3763, sizeof(samples) / 2, 185));
    for (int n = 1; n <= 2; ++n) {
        assert(sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 186) == sizeof(packet));
        for (int i = 0; i < 2048; ++i) assert(packet[i] == n * 2048 + i);
    }
    assert(!sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 186));
    assert(sheprdr_media_stop(office, mic, grant));
    assert(sheprdr_media_guest_close(office, mic, open));
}

static void microphone_packetizes_and_expires(SheprdrMediaSession *office) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    assert(!sheprdr_media_guest_open_microphone(office, 0, 400));
    assert(!sheprdr_media_guest_open_microphone(office, 8000, 801));
    assert(!sheprdr_media_guest_open_microphone(office, 8000, 0));
    uint64_t open = sheprdr_media_guest_open_microphone(office, 8000, 400);
    assert(open);
    uint64_t grant = sheprdr_media_request(office, mic, 7);
    assert(sheprdr_media_permission(office, mic, grant, true));
    SheprdrMediaStatus status = sheprdr_media_status(office, mic);
    assert(status.rate == 8000 && status.frames == 400 && status.capture);
    uint64_t capture = status.capture;
    int16_t audio[1200], packet[400];
    for (int i = 0; i < 1200; ++i) audio[i] = i;
    assert(!sheprdr_media_submit(office, mic, capture, audio, 1, 90));
    assert(sheprdr_media_submit(office, mic, capture, audio, 300, 100));
    assert(!sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 101));
    assert(sheprdr_media_submit(office, mic, capture, audio + 150, 1300, 120));
    assert(!sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 119));
    assert(sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 121) == sizeof(packet));
    for (int i = 0; i < 400; ++i) assert(packet[i] == i);
    // At 8 kHz the 100 ms queue can hold only the newest 800 samples.
    assert(sheprdr_media_submit(office, mic, capture, audio, 800, 130));
    assert(sheprdr_media_submit(office, mic, capture, audio + 800, 800, 140));
    assert(sheprdr_media_status(office, mic).discarded_samples == 400);
    assert(sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 150) == sizeof(packet));
    for (int i = 0; i < 400; ++i) assert(packet[i] == i);
    assert(sheprdr_media_submit(office, mic, capture, audio, 800, 210));
    assert(sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 240) == sizeof(packet));
    for (int i = 0; i < 400; ++i) assert(packet[i] == i);
    assert(!sheprdr_media_take(office, mic, capture, packet, sizeof(packet), 241));
    assert(sheprdr_media_status(office, mic).discarded_samples == 800);
    assert(sheprdr_media_submit(office, mic, capture, audio, 200, 250));
    assert(sheprdr_media_guest_close(office, mic, open));
    status = sheprdr_media_status(office, mic);
    assert(!status.rate && !status.frames && !status.capture);
    open = sheprdr_media_guest_open_microphone(office, 44100, 441);
    status = sheprdr_media_status(office, mic);
    assert(status.capture != capture && status.rate == 44100 && status.frames == 441);
    assert(status.discarded_samples == 0);
    assert(sheprdr_media_submit(office, mic, status.capture, audio, 800, 260));
    assert(!sheprdr_media_take(office, mic, status.capture, audio, sizeof(audio), 261));
    assert(sheprdr_media_stop(office, mic, grant));
    assert(sheprdr_media_guest_close(office, mic, open));
}

typedef struct {
    SheprdrMediaSession *session;
    uint64_t grant;
} Request;

static void *request_mic(void *arg) {
    Request *request = arg;
    request->grant = sheprdr_media_request(request->session, SHEPRDR_MICROPHONE, 7);
    return NULL;
}

static void one_owner(SheprdrMediaSession *office, SheprdrMediaSession *home) {
    Request a = {.session = office}, b = {.session = home};
    pthread_t worker;
    assert(pthread_create(&worker, NULL, request_mic, &a) == 0);
    request_mic(&b);
    assert(pthread_join(worker, NULL) == 0);
    assert((a.grant != 0) != (b.grant != 0));
    Request winner = a.grant ? a : b;
    assert(sheprdr_media_stop(winner.session, SHEPRDR_MICROPHONE, winner.grant));
}

static void replacement_retires_callbacks(SheprdrMedia *media, SheprdrMediaSession *old) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE, camera = SHEPRDR_CAMERA;
    uint64_t pending = sheprdr_media_request(old, mic, 11);
    uint64_t live = sheprdr_media_request(old, camera, 12);
    assert(pending && sheprdr_media_permission(old, camera, live, true));
    assert(sheprdr_media_guest_open_camera(old, live));
    assert(sheprdr_media_status(old, camera).capture);
    SheprdrMediaSession *replacement = sheprdr_media_connect(media, "office", 2);
    assert(replacement);
    assert(!sheprdr_media_permission(old, mic, pending, true));
    assert(!sheprdr_media_status(old, camera).capture);
    assert(!sheprdr_media_request(old, mic, 11));
    assert(!sheprdr_media_guest_open_camera(old, live));
    assert(!sheprdr_media_connect(media, "office", 2));
    assert(!sheprdr_media_connect(media, "office", 1));
    assert(sheprdr_media_status(replacement, mic).state == SHEPRDR_MEDIA_OFF);
    assert(sheprdr_media_status(replacement, camera).state == SHEPRDR_MEDIA_OFF);
    uint64_t current = sheprdr_media_request(replacement, mic, 11);
    assert(current && current != pending);
    assert(!sheprdr_media_permission(replacement, mic, pending, true));
    assert(sheprdr_media_permission(replacement, mic, current, true));
    assert(sheprdr_media_status(replacement, mic).state == SHEPRDR_MEDIA_READY);
    sheprdr_media_session_destroy(replacement);
}

static void wake_camera(void *context) {
    ++*(unsigned *)context;
}

static void compressed_camera(SheprdrMedia *media, SheprdrMediaSession *home) {
    SheprdrMediaSession *office = sheprdr_media_connect(media, "camera", 1);
    assert(office);
    unsigned wakes = 0;
    sheprdr_media_camera_wake(office, wake_camera, &wakes);
    const SheprdrCameraFormat hd = {1280, 720, 30};
    assert(!sheprdr_media_request_camera(office, 7, (SheprdrCameraFormat){0, 720, 30}));
    assert(!sheprdr_media_request_camera(office, 7, (SheprdrCameraFormat){1280, 719, 30}));
    assert(!sheprdr_media_request_camera(office, 7, (SheprdrCameraFormat){1280, 720, 31}));
    assert(!sheprdr_media_request_camera(office, 7, (SheprdrCameraFormat){1922, 1080, 30}));
    uint64_t grant = sheprdr_media_request_camera(office, 7, hd);
    assert(grant && !wakes && !sheprdr_media_request_camera(home, 7, hd));
    assert(sheprdr_media_permission(office, SHEPRDR_CAMERA, grant, true));
    assert(wakes);
    uint64_t open = sheprdr_media_guest_open_camera(office, grant);
    assert(open);
    SheprdrMediaStatus live = sheprdr_media_status(office, SHEPRDR_CAMERA);
    assert(live.capture && live.video.width == 1280 && live.video.height == 720 && live.video.fps == 30);
    uint8_t first = 1, delta = 2, next = 3, received = 0;
    uint64_t id = live.capture;
    assert(!sheprdr_media_submit_video(home, id, 1, true, &first, 1, 1));
    assert(!sheprdr_media_video_ready(home, id));
    assert(!sheprdr_media_video_ready(office, 0));
    assert(sheprdr_media_video_ready(office, id));
    assert(!sheprdr_media_submit(office, SHEPRDR_CAMERA, id, &first, 1, 1));
    assert(!sheprdr_media_submit_video(office, id, 1, false, &delta, 1, 1));
    wakes = 0;
    assert(sheprdr_media_submit_video(office, id, 2, true, &first, 1, 2));
    assert(!sheprdr_media_video_ready(office, id));
    assert(wakes);
    // A delta frame needs the previous picture. It cannot replace it in the one-frame queue.
    assert(!sheprdr_media_submit_video(office, id, 3, false, &delta, 1, 3));
    assert(sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 4) == 1 && received == first);
    assert(sheprdr_media_video_ready(office, id));
    assert(!sheprdr_media_submit_video(office, id, 4, false, &delta, 1, 4));
    assert(sheprdr_media_submit_video(office, id, 5, true, &next, 1, 5));
    assert(sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 6) == 1 && received == next);
    assert(sheprdr_media_submit_video(office, id, 6, false, &delta, 1, 6));
    assert(sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 7) == 1 && received == delta);
    assert(!sheprdr_media_submit_video(office, id, 5, true, &first, 1, 7));
    assert(sheprdr_media_submit_video(office, id, 7, false, &delta, 1, 7));
    assert(!sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 257));
    assert(!sheprdr_media_submit_video(office, id, 8, false, &delta, 1, 258));
    assert(sheprdr_media_submit_video(office, id, 9, true, &first, 1, 259));
    // A delayed guest must ask again before we feed another picture into a buffered encoder.
    assert(sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 260));
    assert(!sheprdr_media_video_ready(office, id));
    assert(!sheprdr_media_take(home, SHEPRDR_CAMERA, id, &received, 1, 261));
    assert(!sheprdr_media_video_ready(office, id));
    assert(!sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 262));
    assert(sheprdr_media_video_ready(office, id));
    assert(sheprdr_media_submit_video(office, id, 10, false, &delta, 1, 263));
    assert(sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 264));
    assert(sheprdr_media_video_ready(office, id));
    assert(sheprdr_media_submit_video(office, id, 11, false, &delta, 1, 265));
    assert(sheprdr_media_take(office, SHEPRDR_CAMERA, id, &received, 1, 415));
    assert(!sheprdr_media_video_ready(office, id));
    assert(sheprdr_media_guest_close(office, SHEPRDR_CAMERA, open));
    assert(sheprdr_media_guest_open_camera(office, grant));
    uint64_t fresh = sheprdr_media_status(office, SHEPRDR_CAMERA).capture;
    assert(!sheprdr_media_video_ready(office, id));
    assert(sheprdr_media_video_ready(office, fresh));
    assert(!sheprdr_media_submit_video(office, id, 10, true, &next, 1, 260));
    assert(!sheprdr_media_submit_video(office, fresh, 10, false, &delta, 1, 260));
    assert(sheprdr_media_submit_video(office, fresh, 1, true, &first, 1, 261));
    wakes = 0;
    sheprdr_media_stop_all(media);
    assert(wakes && !sheprdr_media_take(office, SHEPRDR_CAMERA, fresh, &received, 1, 262));
    sheprdr_media_camera_wake(office, NULL, NULL);
    wakes = 0;
    uint64_t old = grant;
    grant = sheprdr_media_request_camera(office, 7, hd);
    assert(sheprdr_media_permission(office, SHEPRDR_CAMERA, grant, true));
    sheprdr_media_camera_announced(office, old, true);
    assert(!sheprdr_media_status(office, SHEPRDR_CAMERA).announced);
    sheprdr_media_camera_announced(office, grant, true);
    sheprdr_media_camera_announced(office, old, false);
    assert(sheprdr_media_status(office, SHEPRDR_CAMERA).announced);
    sheprdr_media_camera_failed(office);
    assert(!wakes && !sheprdr_media_request_camera(office, 7, hd));
    assert(sheprdr_media_status(office, SHEPRDR_CAMERA).unavailable);
    assert(!sheprdr_media_status(office, SHEPRDR_MICROPHONE).unavailable);
    assert(sheprdr_media_request_camera(home, 7, hd));
    sheprdr_media_stop_all(media);
    sheprdr_media_session_destroy(office);
}

int main(void) {
    SheprdrMedia *media = sheprdr_media_create();
    assert(media);
    SheprdrMediaSession *office = sheprdr_media_connect(media, "office", 1);
    assert(office);
    guest_needs_permission(office);
    demand_cannot_answer_prompt(office);
    SheprdrMediaSession *home = sheprdr_media_connect(media, "home", 1);
    assert(home);
    compressed_camera(media, home);
    one_owner(office, home);
    move_requires_stop(office, home);
    stop_invalidates_samples(media, office, home);
    microphone_preserves_order(office);
    microphone_packetizes_and_expires(office);
    xrdp_keeps_the_partial_packet_across_large_callbacks(office);
    sheprdr_media_session_destroy(home);
    replacement_retires_callbacks(media, office);
    sheprdr_media_session_destroy(office);
    sheprdr_media_destroy(media);
    return 0;
}
