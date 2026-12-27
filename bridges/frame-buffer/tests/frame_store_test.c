#include "sheprdr_frame.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define REQUIRE(condition)                                                     \
    do {                                                                       \
        if (!(condition)) {                                                    \
            fprintf(stderr, "%s:%d: %s failed\n", __FILE__, __LINE__, #condition); \
            exit(1);                                                           \
        }                                                                      \
    } while (0)

static uint8_t pixel(const SheprdrFrame *frame, size_t x, size_t y) {
    return sheprdr_frame_pixels(frame)[y * sheprdr_frame_stride(frame) + x * 4];
}

static void *read_retained_frame(void *argument) {
    SheprdrFrame *frame = argument;
    REQUIRE(sheprdr_frame_generation(frame) == 1);
    REQUIRE(pixel(frame, 0, 0) == 17);
    REQUIRE(pixel(frame, 2, 1) == 0);
    sheprdr_frame_release(frame);
    return NULL;
}

static void test_disjoint_damage_preserves_pixels_and_old_snapshot(void) {
    SheprdrFrameStore *store = sheprdr_frame_store_create();
    REQUIRE(store != NULL);
    REQUIRE(sheprdr_frame_store_begin(store, 1, 3, 2));
    REQUIRE(sheprdr_frame_store_snapshot(store, 0) == NULL);

    const size_t padded_stride = 16;
    uint8_t source[32] = {0};
    memset(source, 17, 4);
    const SheprdrRect first = {0, 0, 1, 1};
    REQUIRE(sheprdr_frame_store_update(store, 1, source, sizeof(source),
                                      padded_stride, &first, 1));

    SheprdrFrame *before = sheprdr_frame_store_snapshot(store, 0);
    REQUIRE(before != NULL);
    REQUIRE(sheprdr_frame_width(before) == 3);
    REQUIRE(sheprdr_frame_height(before) == 2);
    REQUIRE(sheprdr_frame_stride(before) == 12);
    const uint64_t before_revision = sheprdr_frame_revision(before);
    REQUIRE(sheprdr_frame_store_snapshot(store, before_revision) == NULL);

    pthread_t consumer;
    REQUIRE(pthread_create(&consumer, NULL, read_retained_frame,
                           sheprdr_frame_retain(before)) == 0);

    memset(source, 3, 4);
    memset(source + padded_stride + 8, 42, 4);
    const SheprdrRect second = {2, 1, 1, 1};
    REQUIRE(sheprdr_frame_store_update(store, 1, source, sizeof(source),
                                      padded_stride, &second, 1));
    SheprdrFrame *after = sheprdr_frame_store_snapshot(store, before_revision);
    REQUIRE(after != NULL);
    REQUIRE(sheprdr_frame_revision(after) > before_revision);
    REQUIRE(pixel(after, 0, 0) == 17);
    REQUIRE(pixel(after, 2, 1) == 42);
    REQUIRE(pixel(after, 1, 1) == 0);

    REQUIRE(pthread_join(consumer, NULL) == 0);
    sheprdr_frame_store_destroy(store);
    REQUIRE(pixel(before, 2, 1) == 0);
    REQUIRE(pixel(after, 2, 1) == 42);
    sheprdr_frame_release(before);
    sheprdr_frame_release(after);
}

static void test_retired_generations_are_rejected(void) {
    SheprdrFrameStore *store = sheprdr_frame_store_create();
    REQUIRE(store != NULL);
    REQUIRE(sheprdr_frame_store_begin(store, 15, 1, 1));
    const uint8_t source[] = {30, 0, 0, 0};
    const SheprdrRect full = {0, 0, 1, 1};
    REQUIRE(sheprdr_frame_store_update(store, 15, source, sizeof(source), 4, &full, 1));
    SheprdrFrame *old = sheprdr_frame_store_snapshot(store, 0);
    REQUIRE(old != NULL);
    REQUIRE(sheprdr_frame_store_end(store, 15));
    REQUIRE(sheprdr_frame_store_snapshot(store, 0) == NULL);
    REQUIRE(!sheprdr_frame_store_update(store, 15, source, sizeof(source), 4, &full, 1));
    REQUIRE(!sheprdr_frame_store_begin(store, 15, 1, 1));
    REQUIRE(sheprdr_frame_store_begin(store, 16, 1, 1));
    REQUIRE(!sheprdr_frame_store_end(store, 15));
    REQUIRE(!sheprdr_frame_store_update(store, 15, source, sizeof(source), 4, &full, 1));
    REQUIRE(sheprdr_frame_store_snapshot(store, 0) == NULL);
    REQUIRE(sheprdr_frame_store_update(store, 16, source, sizeof(source), 4, &full, 1));
    SheprdrFrame *current = sheprdr_frame_store_snapshot(store, sheprdr_frame_revision(old));
    REQUIRE(current != NULL);
    REQUIRE(sheprdr_frame_generation(current) == 16);
    REQUIRE(pixel(current, 0, 0) == 30);

    sheprdr_frame_release(old);
    sheprdr_frame_release(current);
    sheprdr_frame_store_destroy(store);
}

static uint64_t uptime_ns(void) {
    struct timespec now;
#ifdef __APPLE__
    REQUIRE(clock_gettime(CLOCK_UPTIME_RAW, &now) == 0);
#else
    REQUIRE(clock_gettime(CLOCK_MONOTONIC, &now) == 0);
#endif
    return (uint64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static void test_resize_preserves_retained_pixels_and_only_damage_advances_activity(void) {
    SheprdrFrameStore *store = sheprdr_frame_store_create();
    REQUIRE(store != NULL);
    REQUIRE(!sheprdr_frame_store_resize(store, 7, 1, 1));
    REQUIRE(sheprdr_frame_store_begin(store, 7, 2, 1));
    REQUIRE(sheprdr_frame_store_activity(store, 7).revision == 0);
    REQUIRE(sheprdr_frame_store_activity(store, 7).damage_time_ns == 0);
    const uint8_t source[] = {11, 0, 0, 0, 21, 0, 0, 0};
    const SheprdrRect full = {0, 0, 2, 1};
    const uint64_t before = uptime_ns();
    REQUIRE(sheprdr_frame_store_update(store, 7, source, sizeof(source), 8, &full, 1));
    const SheprdrFrameActivity first = sheprdr_frame_store_activity(store, 7);
    REQUIRE(first.revision > 0 && first.damage_time_ns >= before && first.damage_time_ns <= uptime_ns());
    REQUIRE(sheprdr_frame_store_activity(store, 8).revision == 0);
    REQUIRE(!sheprdr_frame_store_resize(store, 8, 1, 2));
    REQUIRE(!sheprdr_frame_store_resize(store, 7, 8193, 2));
    REQUIRE(!sheprdr_frame_store_resize(store, 7, 1, 0));
    REQUIRE(sheprdr_frame_store_resize(store, 7, 2, 1));
    SheprdrFrame *old = sheprdr_frame_store_snapshot(store, 0);
    REQUIRE(old && sheprdr_frame_revision(old) == first.revision);
    REQUIRE(sheprdr_frame_store_resize(store, 7, 1, 2));
    REQUIRE(sheprdr_frame_store_snapshot(store, 0) == NULL);
    REQUIRE(!sheprdr_frame_store_update(store, 7, source, sizeof(source), 8, &full, 1));
    REQUIRE(sheprdr_frame_store_activity(store, 7).revision == first.revision);
    REQUIRE(sheprdr_frame_store_activity(store, 7).damage_time_ns == first.damage_time_ns);

    const SheprdrRect bottom = {0, 1, 1, 1};
    REQUIRE(sheprdr_frame_store_update(store, 7, source, sizeof(source), 4, &bottom, 1));
    const SheprdrFrameActivity second = sheprdr_frame_store_activity(store, 7);
    REQUIRE(second.revision > first.revision && second.damage_time_ns >= first.damage_time_ns);
    SheprdrFrame *resized = sheprdr_frame_store_snapshot(store, first.revision);
    REQUIRE(resized && sheprdr_frame_revision(resized) == second.revision);
    REQUIRE(sheprdr_frame_generation(resized) == 7);
    REQUIRE(sheprdr_frame_width(resized) == 1 && sheprdr_frame_height(resized) == 2);
    REQUIRE(sheprdr_frame_stride(resized) == 4);
    REQUIRE(pixel(resized, 0, 0) == 0 && pixel(resized, 0, 1) == 21);
    REQUIRE(sheprdr_frame_store_end(store, 7));
    REQUIRE(!sheprdr_frame_store_resize(store, 7, 1, 1));
    REQUIRE(sheprdr_frame_store_activity(store, 7).revision == 0);
    REQUIRE(sheprdr_frame_store_begin(store, 8, 1, 1));
    REQUIRE(!sheprdr_frame_store_resize(store, 7, 1, 2));
    REQUIRE(sheprdr_frame_store_activity(store, 8).damage_time_ns == 0);
    sheprdr_frame_store_destroy(store);
    REQUIRE(sheprdr_frame_width(old) == 2 && sheprdr_frame_height(old) == 1);
    REQUIRE(pixel(old, 0, 0) == 11 && pixel(old, 1, 0) == 21);
    sheprdr_frame_release(old);
    sheprdr_frame_release(resized);
}

static void test_invalid_damage_does_not_partially_apply(void) {
    SheprdrFrameStore *store = sheprdr_frame_store_create();
    REQUIRE(store != NULL);
    REQUIRE(!sheprdr_frame_store_begin(store, 1, SIZE_MAX, 2));
    REQUIRE(sheprdr_frame_store_begin(store, 1, 2, 1));
    const uint8_t original[] = {11, 0, 0, 0, 22, 0, 0, 0};
    const SheprdrRect full = {0, 0, 2, 1};
    REQUIRE(sheprdr_frame_store_update(store, 1, original, sizeof(original), 8, &full, 1));
    SheprdrFrame *old = sheprdr_frame_store_snapshot(store, 0);
    REQUIRE(old != NULL);

    const uint8_t invalid[] = {99, 0, 0, 0, 99, 0, 0, 0};
    const SheprdrRect regions[] = {{0, 0, 1, 1}, {1, 0, 2, 1}};
    REQUIRE(!sheprdr_frame_store_update(store, 1, invalid, sizeof(invalid), 8, regions, 2));
    REQUIRE(!sheprdr_frame_store_update(store, 1, invalid, 7, 8, &full, 1));
    REQUIRE(!sheprdr_frame_store_update(store, 1, invalid, sizeof(invalid), 7, &full, 1));

    SheprdrFrame *current = sheprdr_frame_store_snapshot(store, 0);
    REQUIRE(current != NULL);
    REQUIRE(sheprdr_frame_revision(current) == sheprdr_frame_revision(old));
    REQUIRE(pixel(current, 0, 0) == 11);
    REQUIRE(pixel(current, 1, 0) == 22);
    sheprdr_frame_release(old);
    sheprdr_frame_release(current);
    sheprdr_frame_store_destroy(store);
}

int main(void) {
    test_disjoint_damage_preserves_pixels_and_old_snapshot();
    test_retired_generations_are_rejected();
    test_invalid_damage_does_not_partially_apply();
    test_resize_preserves_retained_pixels_and_only_damage_advances_activity();
    return 0;
}
