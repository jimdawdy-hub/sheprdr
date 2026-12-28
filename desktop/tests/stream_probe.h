#pragma once
#include <atomic>
#include <sheprdr_moonlight.h>

// Count successful submissions to the real bridge. The sandbox deliberately
// has no kernel input devices, so Sunshine cannot inject events into the host.
struct StreamProbe {
    std::atomic_int typed{};
    std::atomic_int presses{}, releases{}, lastKey{}, modifiers{}, clicks{}, x{}, y{}, scroll{};
};
static StreamProbe probe;

extern "C" {
bool __real_sheprdr_moonlight_text(SheprdrMoonlightSession *, const char *, size_t);
bool __wrap_sheprdr_moonlight_text(SheprdrMoonlightSession *s, const char *data, size_t length) {
    if (!__real_sheprdr_moonlight_text(s, data, length)) return false;
    ++probe.typed;
    return true;
}
bool __real_sheprdr_moonlight_key(SheprdrMoonlightSession *, uint16_t, bool, uint8_t);
bool __wrap_sheprdr_moonlight_key(SheprdrMoonlightSession *s, uint16_t key, bool down, uint8_t mods) {
    if (!__real_sheprdr_moonlight_key(s, key, down, mods)) return false;
    probe.lastKey = key;
    probe.modifiers = mods;
    if (down) ++probe.presses;
    else ++probe.releases;
    return true;
}
bool __real_sheprdr_moonlight_pointer(SheprdrMoonlightSession *, uint16_t, uint16_t);
bool __wrap_sheprdr_moonlight_pointer(SheprdrMoonlightSession *s, uint16_t x, uint16_t y) {
    if (!__real_sheprdr_moonlight_pointer(s, x, y)) return false;
    probe.x = x;
    probe.y = y;
    return true;
}
bool __real_sheprdr_moonlight_button(SheprdrMoonlightSession *, uint8_t, bool);
bool __wrap_sheprdr_moonlight_button(SheprdrMoonlightSession *s, uint8_t button, bool down) {
    if (!__real_sheprdr_moonlight_button(s, button, down)) return false;
    if (down && button == 1) ++probe.clicks;
    return true;
}
bool __real_sheprdr_moonlight_scroll(SheprdrMoonlightSession *, int16_t, int16_t);
bool __wrap_sheprdr_moonlight_scroll(SheprdrMoonlightSession *s, int16_t vertical, int16_t horizontal) {
    if (!__real_sheprdr_moonlight_scroll(s, vertical, horizontal)) return false;
    probe.scroll = horizontal;
    return true;
}
}
