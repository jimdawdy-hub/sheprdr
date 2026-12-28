#include "sheprdr_media.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

enum { kind_count = 2 };

static const size_t packet_limit[kind_count] = {
    [SHEPRDR_MICROPHONE] = 4800 * sizeof(int16_t),
    [SHEPRDR_CAMERA] = 1920 * 1080 * 2
};
static const uint64_t max_age_ms[kind_count] = { [SHEPRDR_MICROPHONE] = 100, [SHEPRDR_CAMERA] = 250 };

typedef struct {
    SheprdrMediaSession *owner;
    SheprdrMediaStatus status;
    void *packet;
    size_t size;
    uint64_t recorded_ms;
} Route;

struct SheprdrMedia {
    pthread_mutex_t lock;
    uint64_t serial;
    Route routes[kind_count];
    SheprdrMediaSession *sessions;
};

struct SheprdrMediaSession {
    SheprdrMedia *media;
    SheprdrMediaSession *next;
    bool connected;
    uint64_t generation;
    uint64_t open[kind_count];
    char tile[];
};

SheprdrMedia *sheprdr_media_create(void) {
    SheprdrMedia *media = calloc(1, sizeof(*media));
    if (media && pthread_mutex_init(&media->lock, NULL) != 0) {
        free(media);
        return NULL;
    }
    return media;
}

void sheprdr_media_destroy(SheprdrMedia *media) {
    if (!media) return;
    pthread_mutex_destroy(&media->lock);
    free(media);
}

static void revoke(Route *route) {
    free(route->packet);
    *route = (Route){0};
}

static void disconnect_locked(SheprdrMediaSession *session) {
    session->connected = false;
    for (size_t i = 0; i < kind_count; ++i) {
        session->open[i] = 0;
        Route *route = &session->media->routes[i];
        if (route->owner == session) revoke(route);
    }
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
    pthread_mutex_lock(&media->lock);
    for (SheprdrMediaSession *old = media->sessions; old; old = old->next) {
        if (strcmp(old->tile, tile) != 0) continue;
        if (old->generation >= generation) {
            pthread_mutex_unlock(&media->lock);
            free(session);
            return NULL;
        }
        disconnect_locked(old);
        break;
    }
    session->next = media->sessions;
    media->sessions = session;
    pthread_mutex_unlock(&media->lock);
    return session;
}

void sheprdr_media_disconnect(SheprdrMediaSession *session) {
    if (!session) return;
    pthread_mutex_lock(&session->media->lock);
    disconnect_locked(session);
    pthread_mutex_unlock(&session->media->lock);
}

void sheprdr_media_session_destroy(SheprdrMediaSession *session) {
    if (!session) return;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    disconnect_locked(session);
    SheprdrMediaSession **link = &media->sessions;
    while (*link != session) link = &(*link)->next;
    *link = session->next;
    pthread_mutex_unlock(&media->lock);
    free(session);
}

SheprdrMediaStatus sheprdr_media_status(SheprdrMediaSession *session, SheprdrMediaKind kind) {
    SheprdrMediaStatus result = {0};
    if (!session || (unsigned)kind >= kind_count) return result;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    const Route *route = &media->routes[kind];
    if (route->owner == session) result = route->status;
    pthread_mutex_unlock(&media->lock);
    return result;
}

uint64_t sheprdr_media_request(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t device) {
    if (!session || (unsigned)kind >= kind_count || !device) return 0;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    Route *route = &media->routes[kind];
    uint64_t grant = 0;
    void *packet = session->connected && !route->owner ? malloc(packet_limit[kind]) : NULL;
    if (packet) {
        grant = ++media->serial;
        route->packet = packet;
        route->owner = session;
        route->status = (SheprdrMediaStatus){SHEPRDR_MEDIA_WAITING, device, grant, 0};
    }
    pthread_mutex_unlock(&media->lock);
    return grant;
}

static void update_capture(Route *route, SheprdrMediaKind kind) {
    SheprdrMediaSession *owner = route->owner;
    route->size = 0;
    route->recorded_ms = 0;
    route->status.state = owner->open[kind] ? SHEPRDR_MEDIA_CAPTURING : SHEPRDR_MEDIA_READY;
    route->status.capture = owner->open[kind] ? ++owner->media->serial : 0;
}

bool sheprdr_media_permission(SheprdrMediaSession *session, SheprdrMediaKind kind,
                              uint64_t grant, bool allowed) {
    if (!session || (unsigned)kind >= kind_count) return false;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    Route *route = &media->routes[kind];
    const bool pending = route->owner == session && route->status.grant == grant &&
                         route->status.state == SHEPRDR_MEDIA_WAITING;
    if (pending) {
        if (allowed) update_capture(route, kind);
        else revoke(route);
    }
    pthread_mutex_unlock(&media->lock);
    return pending;
}

bool sheprdr_media_stop(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t grant) {
    if (!session || (unsigned)kind >= kind_count) return false;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    Route *route = &media->routes[kind];
    const bool current = route->owner == session && route->status.grant == grant;
    if (current) revoke(route);
    pthread_mutex_unlock(&media->lock);
    return current;
}

void sheprdr_media_stop_all(SheprdrMedia *media) {
    if (!media) return;
    pthread_mutex_lock(&media->lock);
    for (size_t i = 0; i < kind_count; ++i) revoke(&media->routes[i]);
    pthread_mutex_unlock(&media->lock);
}

uint64_t sheprdr_media_guest_open(SheprdrMediaSession *session, SheprdrMediaKind kind) {
    if (!session || (unsigned)kind >= kind_count) return 0;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    Route *route = &media->routes[kind];
    uint64_t open = 0;
    if (session->connected && !session->open[kind]) {
        open = session->open[kind] = ++media->serial;
        if (route->owner == session && route->status.state == SHEPRDR_MEDIA_READY)
            update_capture(route, kind);
    }
    pthread_mutex_unlock(&media->lock);
    return open;
}

bool sheprdr_media_guest_close(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t open) {
    if (!session || (unsigned)kind >= kind_count || !open) return false;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    Route *route = &media->routes[kind];
    const bool current = session->open[kind] == open;
    if (current) {
        session->open[kind] = 0;
        if (route->owner == session && route->status.state == SHEPRDR_MEDIA_CAPTURING)
            update_capture(route, kind);
    }
    pthread_mutex_unlock(&media->lock);
    return current;
}

bool sheprdr_media_submit(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t capture,
                          const void *data, size_t size, uint64_t recorded_ms) {
    if (!session || (unsigned)kind >= kind_count || !capture || !data || !size ||
        size > packet_limit[kind]) return false;
    SheprdrMedia *media = session->media;
    if (pthread_mutex_trylock(&media->lock) != 0) return false;
    Route *route = &media->routes[kind];
    const bool accept = route->owner == session && route->status.capture == capture &&
                        recorded_ms >= route->recorded_ms;
    if (accept) {
        memcpy(route->packet, data, size);
        route->size = size;
        route->recorded_ms = recorded_ms;
    }
    pthread_mutex_unlock(&media->lock);
    return accept;
}

size_t sheprdr_media_take(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t capture,
                          void *data, size_t capacity, uint64_t now_ms) {
    if (!session || (unsigned)kind >= kind_count || !capture || !data) return 0;
    SheprdrMedia *media = session->media;
    pthread_mutex_lock(&media->lock);
    Route *route = &media->routes[kind];
    size_t size = 0;
    if (route->owner == session && route->status.capture == capture && route->size) {
        if (route->size <= capacity && now_ms >= route->recorded_ms &&
            now_ms - route->recorded_ms < max_age_ms[kind]) {
            size = route->size;
            memcpy(data, route->packet, size);
        }
        route->size = 0;
    }
    pthread_mutex_unlock(&media->lock);
    return size;
}
