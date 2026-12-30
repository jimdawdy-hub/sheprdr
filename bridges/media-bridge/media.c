#include "sheprdr_media.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { kind_count = 2 };

static const size_t packet_limit[kind_count] = {
    [SHEPRDR_MICROPHONE] = SHEPRDR_MEDIA_MAX_AUDIO_BYTES,
    [SHEPRDR_CAMERA] = SHEPRDR_MEDIA_MAX_VIDEO_BYTES
};
static const uint64_t max_age_ms[kind_count] = { [SHEPRDR_MICROPHONE] = 100, [SHEPRDR_CAMERA] = 250 };

// A capture callback can split a guest packet or span several. Keep each
// sample's arrival time so a fresh tail cannot extend an old fragment's life.
enum { audio_slots = 2 * SHEPRDR_MEDIA_MAX_AUDIO_BYTES / sizeof(int16_t) };
typedef struct {
    int16_t samples[audio_slots];
    uint64_t times[audio_slots];
    size_t head, count;
} AudioQueue;

typedef struct {
    SheprdrMediaSession *owner;
    SheprdrMediaStatus status;
    void *packet;
    size_t size;
    uint64_t recorded_ms;
    uint64_t video_sequence;
    uint64_t last_video_take_ms;
    bool wait_for_request;
} Route;

struct SheprdrMedia {
    pthread_mutex_t locks[kind_count];
    atomic_uint_fast64_t serial;
    Route routes[kind_count];
    SheprdrMediaSession *sessions;
};

struct SheprdrMediaSession {
    SheprdrMedia *media;
    SheprdrMediaSession *next;
    bool connected;
    uint64_t generation;
    uint64_t open[kind_count];
    uint32_t rate, frames;
    bool failed[kind_count];
    void (*camera_wake)(void *);
    void *camera_context;
    char tile[];
};

SheprdrMedia *sheprdr_media_create(void) {
    SheprdrMedia *media = calloc(1, sizeof(*media));
    if (!media) return NULL;
    atomic_init(&media->serial, 0);
    for (size_t i = 0; i < kind_count; ++i) {
        if (pthread_mutex_init(&media->locks[i], NULL) != 0) {
            while (i) pthread_mutex_destroy(&media->locks[--i]);
            free(media);
            return NULL;
        }
    }
    return media;
}

void sheprdr_media_destroy(SheprdrMedia *media) {
    if (!media) return;
    for (size_t i = 0; i < kind_count; ++i) pthread_mutex_destroy(&media->locks[i]);
    free(media);
}

// Lock both routes for session changes. Never hold the mic lock while waiting for a frame copy.
static void lock_routes(SheprdrMedia *media) {
    pthread_mutex_lock(&media->locks[SHEPRDR_CAMERA]);
    pthread_mutex_lock(&media->locks[SHEPRDR_MICROPHONE]);
}

static void unlock_routes(SheprdrMedia *media) {
    pthread_mutex_unlock(&media->locks[SHEPRDR_MICROPHONE]);
    pthread_mutex_unlock(&media->locks[SHEPRDR_CAMERA]);
}

void sheprdr_media_camera_wake(SheprdrMediaSession *session, void (*wake)(void *), void *context) {
    if (!session) return;
    pthread_mutex_lock(&session->media->locks[SHEPRDR_CAMERA]);
    if (session->connected) {
        session->camera_wake = wake;
        session->camera_context = context;
    }
    pthread_mutex_unlock(&session->media->locks[SHEPRDR_CAMERA]);
}

static void wake_camera(SheprdrMediaSession *session) {
    if (session->camera_wake) session->camera_wake(session->camera_context);
}

void sheprdr_media_camera_announced(SheprdrMediaSession *session, uint64_t grant, bool announced) {
    if (!session || !grant) return;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[SHEPRDR_CAMERA]);
    Route *route = &media->routes[SHEPRDR_CAMERA];
    if (route->owner == session && route->status.grant == grant)
        route->status.announced = announced;
    pthread_mutex_unlock(&media->locks[SHEPRDR_CAMERA]);
}

void sheprdr_media_camera_requested(SheprdrMediaSession *session, uint64_t grant, bool refused) {
    if (!session || !grant) return;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[SHEPRDR_CAMERA]);
    Route *route = &media->routes[SHEPRDR_CAMERA];
    if (route->owner == session && route->status.grant == grant) {
        route->status.video_requests++;
        if (refused) route->status.video_refused++;
    }
    pthread_mutex_unlock(&media->locks[SHEPRDR_CAMERA]);
}

void sheprdr_media_camera_sent(SheprdrMediaSession *session, uint64_t capture) {
    if (!session || !capture) return;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[SHEPRDR_CAMERA]);
    Route *route = &media->routes[SHEPRDR_CAMERA];
    if (route->owner == session && route->status.capture == capture) {
        route->status.video_sent++;
        route->status.video_total_sent++;
    }
    pthread_mutex_unlock(&media->locks[SHEPRDR_CAMERA]);
}

bool sheprdr_media_video_ready(SheprdrMediaSession *session, uint64_t capture) {
    if (!session || !capture) return false;
    SheprdrMedia *media = session->media;
    if (pthread_mutex_trylock(&media->locks[SHEPRDR_CAMERA]) != 0) return false;
    const Route *route = &media->routes[SHEPRDR_CAMERA];
    bool ready = route->owner == session && route->status.capture == capture &&
                 route->status.video.width && !route->size && !route->wait_for_request;
    pthread_mutex_unlock(&media->locks[SHEPRDR_CAMERA]);
    return ready;
}

static void revoke(SheprdrMedia *media, SheprdrMediaKind kind) {
    Route *route = &media->routes[kind];
    if (kind == SHEPRDR_CAMERA && route->owner) {
        route->owner->open[kind] = 0;
        wake_camera(route->owner);
    }
    free(route->packet);
    *route = (Route){0};
}

static void disconnect_locked(SheprdrMediaSession *session) {
    session->connected = false;
    for (size_t i = 0; i < kind_count; ++i) {
        session->open[i] = 0;
        Route *route = &session->media->routes[i];
        if (route->owner == session) revoke(session->media, i);
    }
    session->camera_wake = NULL;
    session->camera_context = NULL;
}

SheprdrMediaSession *sheprdr_media_connect(SheprdrMedia *media, const char *tile, uint64_t generation) {
    if (!media || !tile || !*tile || !generation) return NULL;
    const size_t length = strlen(tile) + 1;
    SheprdrMediaSession *session = calloc(1, sizeof(*session) + length);
    if (!session) return NULL;
    session->media = media;
    session->generation = generation;
    session->connected = true;
    memcpy(session->tile, tile, length);
    lock_routes(media);
    for (SheprdrMediaSession *old = media->sessions; old; old = old->next) {
        if (strcmp(old->tile, tile) != 0) continue;
        if (old->generation >= generation) {
            unlock_routes(media);
            free(session);
            return NULL;
        }
        disconnect_locked(old);
        break;
    }
    session->next = media->sessions;
    media->sessions = session;
    unlock_routes(media);
    return session;
}

void sheprdr_media_disconnect(SheprdrMediaSession *session) {
    if (!session) return;
    lock_routes(session->media);
    disconnect_locked(session);
    unlock_routes(session->media);
}

void sheprdr_media_session_destroy(SheprdrMediaSession *session) {
    if (!session) return;
    SheprdrMedia *media = session->media;
    lock_routes(media);
    disconnect_locked(session);
    SheprdrMediaSession **link = &media->sessions;
    while (*link != session) link = &(*link)->next;
    *link = session->next;
    unlock_routes(media);
    free(session);
}

SheprdrMediaStatus sheprdr_media_status(SheprdrMediaSession *session, SheprdrMediaKind kind) {
    SheprdrMediaStatus result = {0};
    if (!session || (unsigned)kind >= kind_count) return result;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    const Route *route = &media->routes[kind];
    if (route->owner == session) result = route->status;
    result.unavailable = session->failed[kind];
    pthread_mutex_unlock(&media->locks[kind]);
    return result;
}

static uint64_t request(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t device,
                        SheprdrCameraFormat video) {
    if (!session || (unsigned)kind >= kind_count || !device) return 0;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    Route *route = &media->routes[kind];
    uint64_t grant = 0;
    const size_t bytes = kind == SHEPRDR_MICROPHONE ? sizeof(AudioQueue) : packet_limit[kind];
    const bool available = !session->failed[kind];
    void *packet = session->connected && available && !route->owner ? malloc(bytes) : NULL;
    if (packet) {
        grant = ++media->serial;
        route->packet = packet;
        route->owner = session;
        route->status = (SheprdrMediaStatus){
            .state = SHEPRDR_MEDIA_WAITING, .device = device, .grant = grant, .video = video};
    }
    pthread_mutex_unlock(&media->locks[kind]);
    return grant;
}

uint64_t sheprdr_media_request(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t device) {
    return request(session, kind, device, (SheprdrCameraFormat){0});
}

uint64_t sheprdr_media_request_camera(SheprdrMediaSession *session, uint64_t device, SheprdrCameraFormat video) {
    if (!video.width || video.width > 1920 || video.width % 2 ||
        !video.height || video.height > 1080 || video.height % 2 ||
        !video.fps || video.fps > 30) return 0;
    return request(session, SHEPRDR_CAMERA, device, video);
}

static void update_capture(Route *route, SheprdrMediaKind kind) {
    SheprdrMediaSession *owner = route->owner;
    route->size = 0;
    route->recorded_ms = 0;
    route->video_sequence = 0;
    route->last_video_take_ms = 0;
    route->wait_for_request = false;
    route->status.state = owner->open[kind] ? SHEPRDR_MEDIA_CAPTURING : SHEPRDR_MEDIA_READY;
    route->status.capture = owner->open[kind] ? ++owner->media->serial : 0;
    if (kind == SHEPRDR_MICROPHONE) {
        AudioQueue *queue = route->packet;
        queue->head = queue->count = 0;
        route->status.discarded_samples = 0;
        route->status.rate = owner->open[kind] ? owner->rate : 0;
        route->status.frames = owner->open[kind] ? owner->frames : 0;
    } else if (route->status.capture) {
        route->status.video_starts++;
        route->status.video_requested = false;
        route->status.video_queued = 0;
        route->status.video_sent = 0;
    }
}

bool sheprdr_media_permission(SheprdrMediaSession *session, SheprdrMediaKind kind,
                              uint64_t grant, bool allowed) {
    if (!session || (unsigned)kind >= kind_count) return false;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    Route *route = &media->routes[kind];
    const bool pending = route->owner == session && route->status.grant == grant &&
                         route->status.state == SHEPRDR_MEDIA_WAITING;
    if (pending) {
        if (allowed) {
            update_capture(route, kind);
            if (kind == SHEPRDR_CAMERA) wake_camera(session);
        } else revoke(media, kind);
    }
    pthread_mutex_unlock(&media->locks[kind]);
    return pending;
}

bool sheprdr_media_stop(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t grant) {
    if (!session || (unsigned)kind >= kind_count) return false;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    Route *route = &media->routes[kind];
    const bool current = route->owner == session && route->status.grant == grant;
    if (current) revoke(media, kind);
    pthread_mutex_unlock(&media->locks[kind]);
    return current;
}

void sheprdr_media_stop_all(SheprdrMedia *media) {
    if (!media) return;
    lock_routes(media);
    for (size_t i = 0; i < kind_count; ++i) revoke(media, i);
    unlock_routes(media);
}

static uint64_t guest_open(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t grant,
                           uint32_t rate, uint32_t frames) {
    if (!session) return 0;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    Route *route = &media->routes[kind];
    uint64_t open = 0;
    const bool ready = route->owner == session && route->status.state == SHEPRDR_MEDIA_READY;
    const bool allowed = kind == SHEPRDR_MICROPHONE || (ready && route->status.grant == grant);
    if (session->connected && !session->open[kind] && allowed) {
        open = session->open[kind] = ++media->serial;
        if (kind == SHEPRDR_MICROPHONE) {
            session->rate = rate;
            session->frames = frames;
            session->failed[kind] = false;
        }
        if (ready) update_capture(route, kind);
    }
    pthread_mutex_unlock(&media->locks[kind]);
    return open;
}

uint64_t sheprdr_media_guest_open_microphone(SheprdrMediaSession *session, uint32_t rate,
                                              uint32_t frames) {
    if (rate < 8000 || rate > 48000 || !frames || frames > rate / 10) return 0;
    return guest_open(session, SHEPRDR_MICROPHONE, 0, rate, frames);
}

uint64_t sheprdr_media_guest_open_camera(SheprdrMediaSession *session, uint64_t advertised_grant) {
    return guest_open(session, SHEPRDR_CAMERA, advertised_grant, 0, 0);
}

static void channel_failed(SheprdrMediaSession *session, SheprdrMediaKind kind) {
    if (!session) return;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    session->failed[kind] = true;
    session->open[kind] = 0;
    if (media->routes[kind].owner == session) revoke(media, kind);
    pthread_mutex_unlock(&media->locks[kind]);
}

void sheprdr_media_microphone_failed(SheprdrMediaSession *session) {
    channel_failed(session, SHEPRDR_MICROPHONE);
}

void sheprdr_media_camera_failed(SheprdrMediaSession *session) {
    channel_failed(session, SHEPRDR_CAMERA);
}

bool sheprdr_media_guest_close(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t open) {
    if (!session || (unsigned)kind >= kind_count || !open) return false;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    Route *route = &media->routes[kind];
    const bool current = session->open[kind] == open;
    if (current) {
        session->open[kind] = 0;
        if (route->owner == session && route->status.state == SHEPRDR_MEDIA_CAPTURING)
            update_capture(route, kind);
    }
    pthread_mutex_unlock(&media->locks[kind]);
    return current;
}

// Keep up to 100 ms of complete packets plus the unfinished packet. Both
// parts still expire sample by sample at 100 ms, including across wraparound.
static size_t audio_limit(const Route *route) {
    const size_t frames = route->status.frames;
    return (route->status.rate / 10 / frames + 1) * frames;
}

static size_t expire_audio(AudioQueue *queue, size_t limit, uint64_t now_ms) {
    const size_t before = queue->count;
    while (queue->count && now_ms >= queue->times[queue->head] &&
           now_ms - queue->times[queue->head] >= max_age_ms[SHEPRDR_MICROPHONE]) {
        if (++queue->head == limit) queue->head = 0;
        --queue->count;
    }
    return before - queue->count;
}

static void queue_audio(Route *route, const uint8_t *data, size_t bytes, uint64_t recorded_ms) {
    AudioQueue *queue = route->packet;
    const size_t limit = audio_limit(route);
    route->status.discarded_samples += expire_audio(queue, limit, recorded_ms);
    size_t tail = (queue->head + queue->count) % limit;
    for (size_t i = 0; i < bytes; i += sizeof(int16_t)) {
        memcpy(&queue->samples[tail], data + i, sizeof(int16_t));
        queue->times[tail] = recorded_ms;
        if (++tail == limit) tail = 0;
    }
    queue->count += bytes / sizeof(int16_t);
    if (queue->count >= limit) {
        const size_t frames = route->status.frames;
        const size_t keep = limit - frames + queue->count % frames;
        route->status.discarded_samples += queue->count - keep;
        queue->count = keep;
        queue->head = (tail + limit - queue->count) % limit;
    }
}

static size_t take_audio(Route *route, void *data, size_t capacity, uint64_t now_ms) {
    AudioQueue *queue = route->packet;
    const size_t limit = audio_limit(route), frames = route->status.frames;
    route->status.discarded_samples += expire_audio(queue, limit, now_ms);
    if (queue->count < frames || capacity < frames * sizeof(int16_t) ||
        now_ms < queue->times[(queue->head + frames - 1) % limit]) return 0;
    const size_t first = frames < limit - queue->head ? frames : limit - queue->head;
    memcpy(data, queue->samples + queue->head, first * sizeof(int16_t));
    memcpy((uint8_t *)data + first * sizeof(int16_t), queue->samples, (frames - first) * sizeof(int16_t));
    queue->head = (queue->head + frames) % limit;
    queue->count -= frames;
    return frames * sizeof(int16_t);
}

static bool submit(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t capture,
                   const void *data, size_t size, uint64_t recorded_ms, uint64_t sequence, bool keyframe) {
    if (!session || (unsigned)kind >= kind_count || !capture || !data || !size ||
        size > packet_limit[kind] || (kind == SHEPRDR_MICROPHONE && size % sizeof(int16_t))) return false;
    SheprdrMedia *media = session->media;
    if (pthread_mutex_trylock(&media->locks[kind]) != 0) return false;
    Route *route = &media->routes[kind];
    bool accept = route->owner == session && route->status.capture == capture &&
                  recorded_ms >= route->recorded_ms;
    if (accept && route->status.video.width) {
        // A delta picture cannot displace its reference or follow a gap.
        accept = sequence > route->video_sequence &&
                 (keyframe || (!route->size && route->video_sequence && sequence == route->video_sequence + 1));
    } else if (sequence) accept = false;
    if (accept) {
        if (kind == SHEPRDR_MICROPHONE) {
            queue_audio(route, data, size, recorded_ms);
        } else {
            memcpy(route->packet, data, size);
            route->size = size;
            route->video_sequence = sequence;
            route->status.video_queued++;
            wake_camera(session);
        }
        route->recorded_ms = recorded_ms;
    }
    pthread_mutex_unlock(&media->locks[kind]);
    return accept;
}

bool sheprdr_media_submit(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t capture,
                          const void *data, size_t size, uint64_t recorded_ms) {
    return submit(session, kind, capture, data, size, recorded_ms, 0, false);
}

bool sheprdr_media_submit_video(SheprdrMediaSession *session, uint64_t capture, uint64_t sequence,
                                bool keyframe, const void *data, size_t size, uint64_t recorded_ms) {
    return sequence && submit(session, SHEPRDR_CAMERA, capture, data, size, recorded_ms, sequence, keyframe);
}

size_t sheprdr_media_take(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t capture,
                          void *data, size_t capacity, uint64_t now_ms) {
    if (!session || (unsigned)kind >= kind_count || !capture || !data) return 0;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->locks[kind]);
    Route *route = &media->routes[kind];
    size_t size = 0;
    if (route->owner != session || route->status.capture != capture) {
        pthread_mutex_unlock(&media->locks[kind]);
        return 0;
    }
    // The camera worker takes a picture only to answer a guest sample request.
    if (kind == SHEPRDR_CAMERA) {
        route->status.video_requested = true;
        route->wait_for_request = false;
    }
    if (kind == SHEPRDR_MICROPHONE) {
        size = take_audio(route, data, capacity, now_ms);
    } else if (route->size && now_ms >= route->recorded_ms) {
        if (now_ms - route->recorded_ms >= max_age_ms[kind]) {
            route->size = 0;
            route->video_sequence = 0;
        } else if (route->size <= capacity) {
            // A picture can wait one request interval in the encoder and
            // another in the queue. On slow links, wait for actual demand.
            route->wait_for_request = route->last_video_take_ms &&
                now_ms >= route->last_video_take_ms + max_age_ms[kind] / 2;
            route->last_video_take_ms = now_ms;
            size = route->size;
            memcpy(data, route->packet, size);
            route->size = 0;
        }
    }
    pthread_mutex_unlock(&media->locks[kind]);
    return size;
}
