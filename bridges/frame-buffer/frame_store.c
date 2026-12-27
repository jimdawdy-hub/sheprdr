#include "sheprdr_frame.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { bytes_per_pixel = 4, max_frame_dimension = 8192 };

struct SheprdrFrameStore {
    pthread_mutex_t lock;
    uint64_t generation;
    uint64_t revision;
    uint64_t damage_time_ns;
    size_t width;
    size_t height;
    size_t stride;
    uint8_t *pixels;
    bool has_damage;
};

struct SheprdrFrame {
    atomic_uint references;
    uint64_t generation;
    uint64_t revision;
    size_t width;
    size_t height;
    size_t stride;
    uint8_t pixels[];
};

SheprdrFrameStore *sheprdr_frame_store_create(void) {
    SheprdrFrameStore *store = calloc(1, sizeof(*store));
    if (store != NULL && pthread_mutex_init(&store->lock, NULL) != 0) {
        free(store);
        return NULL;
    }
    return store;
}

void sheprdr_frame_store_destroy(SheprdrFrameStore *store) {
    if (store != NULL) {
        pthread_mutex_destroy(&store->lock);
        free(store->pixels);
        free(store);
    }
}

static bool replace_pixels_locked(SheprdrFrameStore *store, size_t width, size_t height) {
    if (width == 0 || height == 0 || width > max_frame_dimension || height > max_frame_dimension)
        return false;
    const size_t stride = width * bytes_per_pixel;
    uint8_t *new_pixels = calloc(height, stride);
    if (new_pixels == NULL) return false;
    free(store->pixels);
    store->pixels = new_pixels;
    store->width = width;
    store->height = height;
    store->stride = stride;
    store->has_damage = false;
    return true;
}

bool sheprdr_frame_store_begin(SheprdrFrameStore *store, uint64_t generation,
                               size_t width, size_t height) {
    pthread_mutex_lock(&store->lock);
    const bool started = generation > store->generation && replace_pixels_locked(store, width, height);
    if (started) {
        store->generation = generation;
        store->damage_time_ns = 0;
    }
    pthread_mutex_unlock(&store->lock);
    return started;
}

bool sheprdr_frame_store_resize(SheprdrFrameStore *store, uint64_t generation,
                                size_t width, size_t height) {
    pthread_mutex_lock(&store->lock);
    const bool active = generation == store->generation && store->pixels != NULL;
    const bool unchanged = width == store->width && height == store->height;
    const bool ready = active && (unchanged || replace_pixels_locked(store, width, height));
    pthread_mutex_unlock(&store->lock);
    return ready;
}

SheprdrFrameActivity sheprdr_frame_store_activity(SheprdrFrameStore *store, uint64_t generation) {
    SheprdrFrameActivity activity = {0};
    pthread_mutex_lock(&store->lock);
    if (generation == store->generation && store->pixels && store->damage_time_ns) {
        activity.revision = store->revision;
        activity.damage_time_ns = store->damage_time_ns;
    }
    pthread_mutex_unlock(&store->lock);
    return activity;
}

bool sheprdr_frame_store_end(SheprdrFrameStore *store, uint64_t generation) {
    pthread_mutex_lock(&store->lock);
    const bool active = generation == store->generation && store->pixels != NULL;
    if (active) {
        free(store->pixels);
        store->pixels = NULL;
        store->has_damage = false;
    }
    pthread_mutex_unlock(&store->lock);
    return active;
}

static bool valid_damage(const SheprdrFrameStore *store, size_t source_length,
                         size_t source_stride, const SheprdrRect *rects, size_t rect_count) {
    if (source_length < store->stride || source_stride < store->stride ||
        store->height - 1 > (source_length - store->stride) / source_stride) {
        return false;
    }
    for (size_t i = 0; i < rect_count; i++) {
        const SheprdrRect rect = rects[i];
        if (rect.width == 0 || rect.height == 0 ||
            rect.x >= store->width || rect.y >= store->height ||
            rect.width > store->width - rect.x ||
            rect.height > store->height - rect.y) {
            return false;
        }
    }
    return true;
}

bool sheprdr_frame_store_update(SheprdrFrameStore *store, uint64_t generation,
                                const uint8_t *source, size_t source_length,
                                size_t source_stride, const SheprdrRect *rects,
                                size_t rect_count) {
    if (source == NULL || rects == NULL || rect_count == 0) {
        return false;
    }
    pthread_mutex_lock(&store->lock);
    if (generation != store->generation || store->pixels == NULL ||
        !valid_damage(store, source_length, source_stride, rects, rect_count)) {
        pthread_mutex_unlock(&store->lock);
        return false;
    }
    for (size_t i = 0; i < rect_count; i++) {
        const SheprdrRect rect = rects[i];
        const size_t x_bytes = rect.x * bytes_per_pixel;
        for (size_t row = rect.y; row < rect.y + rect.height; row++) {
            memcpy(store->pixels + row * store->stride + x_bytes,
                   source + row * source_stride + x_bytes, rect.width * bytes_per_pixel);
        }
    }
    struct timespec now;
#ifdef __APPLE__
    const clockid_t uptime = CLOCK_UPTIME_RAW;
#else
    const clockid_t uptime = CLOCK_MONOTONIC;
#endif
    if (clock_gettime(uptime, &now) == 0)
        store->damage_time_ns = (uint64_t)now.tv_sec * 1000000000 + now.tv_nsec;
    store->revision++;
    store->has_damage = true;
    pthread_mutex_unlock(&store->lock);
    return true;
}

SheprdrFrame *sheprdr_frame_store_snapshot(SheprdrFrameStore *store,
                                         uint64_t after_revision) {
    pthread_mutex_lock(&store->lock);
    if (!store->has_damage || store->revision <= after_revision) {
        pthread_mutex_unlock(&store->lock);
        return NULL;
    }
    const size_t bytes = store->height * store->stride;
    SheprdrFrame *frame = malloc(sizeof(*frame) + bytes);
    if (frame != NULL) {
        atomic_init(&frame->references, 1);
        frame->generation = store->generation;
        frame->revision = store->revision;
        frame->width = store->width;
        frame->height = store->height;
        frame->stride = store->stride;
        memcpy(frame->pixels, store->pixels, bytes);
    }
    pthread_mutex_unlock(&store->lock);
    return frame;
}

SheprdrFrame *sheprdr_frame_retain(SheprdrFrame *frame) {
    atomic_fetch_add_explicit(&frame->references, 1, memory_order_relaxed);
    return frame;
}

void sheprdr_frame_release(SheprdrFrame *frame) {
    if (frame != NULL && atomic_fetch_sub_explicit(&frame->references, 1, memory_order_acq_rel) == 1) {
        free(frame);
    }
}

uint64_t sheprdr_frame_generation(const SheprdrFrame *frame) { return frame->generation; }
uint64_t sheprdr_frame_revision(const SheprdrFrame *frame) { return frame->revision; }
size_t sheprdr_frame_width(const SheprdrFrame *frame) { return frame->width; }
size_t sheprdr_frame_height(const SheprdrFrame *frame) { return frame->height; }
size_t sheprdr_frame_stride(const SheprdrFrame *frame) { return frame->stride; }
const uint8_t *sheprdr_frame_pixels(const SheprdrFrame *frame) { return frame->pixels; }
