#ifndef SHEPRDR_FRAME_H
#define SHEPRDR_FRAME_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SheprdrFrameStore SheprdrFrameStore;
typedef struct SheprdrFrame SheprdrFrame;

typedef struct {
    uint64_t revision;
    uint64_t damage_time_ns; // Monotonic uptime, excluding sleep.
} SheprdrFrameActivity;

typedef struct {
    size_t x;
    size_t y;
    size_t width;
    size_t height;
} SheprdrRect;

// A store is safe to call across transport and presentation threads. Stop
// those callers before destroying it. Retained frames outlive the store.
SheprdrFrameStore *sheprdr_frame_store_create(void);
void sheprdr_frame_store_destroy(SheprdrFrameStore *store);
bool sheprdr_frame_store_begin(SheprdrFrameStore *store, uint64_t generation,
                               size_t width, size_t height);
// Changes dimensions only for an active generation. Snapshots remain unavailable
// until damage arrives at the new size. Retained frames remain valid.
bool sheprdr_frame_store_resize(SheprdrFrameStore *store, uint64_t generation,
                                size_t width, size_t height);
// No pixel copy. Returns zeroes before first damage and for inactive generations.
SheprdrFrameActivity sheprdr_frame_store_activity(SheprdrFrameStore *store, uint64_t generation);
bool sheprdr_frame_store_end(SheprdrFrameStore *store, uint64_t generation);
// Damage comes from a complete four-bytes-per-pixel BGRX source buffer.
// All rectangles are validated before any pixels change.
bool sheprdr_frame_store_update(SheprdrFrameStore *store, uint64_t generation,
                                const uint8_t *source, size_t source_length,
                                size_t source_stride, const SheprdrRect *rects,
                                size_t rect_count);
// Returns a retained immutable frame when a newer revision exists.
SheprdrFrame *sheprdr_frame_store_snapshot(SheprdrFrameStore *store,
                                         uint64_t after_revision);

SheprdrFrame *sheprdr_frame_retain(SheprdrFrame *frame);
void sheprdr_frame_release(SheprdrFrame *frame);
uint64_t sheprdr_frame_generation(const SheprdrFrame *frame);
uint64_t sheprdr_frame_revision(const SheprdrFrame *frame);
size_t sheprdr_frame_width(const SheprdrFrame *frame);
size_t sheprdr_frame_height(const SheprdrFrame *frame);
size_t sheprdr_frame_stride(const SheprdrFrame *frame);
const uint8_t *sheprdr_frame_pixels(const SheprdrFrame *frame);

#ifdef __cplusplus
}
#endif
#endif
