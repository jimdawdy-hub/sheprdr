#pragma once

#include <cstddef>
#include <cstdint>
#include <memory>

class DesktopAudio final {
public:
    DesktopAudio();
    ~DesktopAudio();
    DesktopAudio(const DesktopAudio &) = delete;
    DesktopAudio &operator=(const DesktopAudio &) = delete;

    // GUI thread. Each desktop starts muted.
    void setEnabled(bool enabled);
    bool enabled() const;

    // Transport threads lend interleaved PCM16 samples for this call only.
    // Count is in samples, not frames. A null pointer ends playback.
    void append(const int16_t *samples, size_t count, uint32_t rate, uint16_t channels);

private:
    struct State;
    const std::shared_ptr<State> state;
    bool started = false;
};
