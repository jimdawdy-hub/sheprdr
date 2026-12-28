#include "sheprdr_media.h"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <pthread.h>

static void guest_needs_permission(SheprdrMediaSession *office) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    uint64_t open = sheprdr_media_guest_open_microphone(office);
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
    uint64_t next = sheprdr_media_guest_open_microphone(office);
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
    uint64_t open = sheprdr_media_guest_open_microphone(office);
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
    uint64_t office_open = sheprdr_media_guest_open_microphone(office);
    uint64_t home_open = sheprdr_media_guest_open_microphone(home);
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

static void latest_packet_only(SheprdrMediaSession *office) {
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    uint64_t grant = sheprdr_media_request(office, mic, 7);
    assert(sheprdr_media_permission(office, mic, grant, true));
    uint64_t open = sheprdr_media_guest_open_microphone(office);
    assert(open);
    uint64_t capture = sheprdr_media_status(office, mic).capture;
    assert(capture);
    int16_t old = 123, next = -456, output = 0;
    assert(!sheprdr_media_submit(office, mic, capture, &old, SIZE_MAX, 50));
    assert(sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 100));
    assert(sheprdr_media_submit(office, mic, capture, &next, sizeof(next), 120));
    assert(!sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 110));
    assert(sheprdr_media_take(office, mic, capture, &output, sizeof(output), 121) == sizeof(next));
    assert(output == next);
    assert(!sheprdr_media_take(office, mic, capture, &output, sizeof(output), 122));
    assert(sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 140));
    assert(!sheprdr_media_take(office, mic, capture, &output, sizeof(output), 240));
    assert(output == next);
    assert(sheprdr_media_submit(office, mic, capture, &old, sizeof(old), 300));
    assert(sheprdr_media_guest_close(office, mic, open));
    open = sheprdr_media_guest_open_microphone(office);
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

int main(void) {
    SheprdrMedia *media = sheprdr_media_create();
    assert(media);
    SheprdrMediaSession *office = sheprdr_media_connect(media, "office", 1);
    assert(office);
    guest_needs_permission(office);
    demand_cannot_answer_prompt(office);
    SheprdrMediaSession *home = sheprdr_media_connect(media, "home", 1);
    assert(home);
    one_owner(office, home);
    move_requires_stop(office, home);
    stop_invalidates_samples(media, office, home);
    latest_packet_only(office);
    sheprdr_media_session_destroy(home);
    replacement_retires_callbacks(media, office);
    sheprdr_media_session_destroy(office);
    sheprdr_media_destroy(media);
    return 0;
}
