#include "audio.h"
#include <pulse/pulseaudio.h>
#include <sys/eventfd.h>
#include <unistd.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <mutex>
#include <thread>

namespace {
using Samples = std::array<int16_t, 96000 / 10 * 2>;
constexpr size_t failed = size_t(-1);

// Only the playback thread touches libpulse. Both connection handshakes
// progress asynchronously as its main loop dispatches server events.
struct Output {
    pa_context *context = nullptr;
    pa_stream *stream = nullptr;

    ~Output() { reset(); }

    void reset() {
        if (stream) {
            pa_stream_disconnect(stream);
            pa_stream_unref(stream);
            stream = nullptr;
        }
        if (context) {
            pa_context_disconnect(context);
            pa_context_unref(context);
            context = nullptr;
        }
    }

    size_t writable(pa_mainloop_api *api, const pa_sample_spec &spec) {
        if (!context) {
            context = pa_context_new(api, "Sheprdr");
            if (!context || pa_context_connect(context, nullptr, PA_CONTEXT_NOAUTOSPAWN, nullptr) < 0)
                return failed;
        }
        auto connection = pa_context_get_state(context);
        if (!PA_CONTEXT_IS_GOOD(connection)) return failed;
        if (connection != PA_CONTEXT_READY) return 0;

        if (!stream) {
            stream = pa_stream_new(context, "Desktop audio", &spec, nullptr);
            const uint32_t frame = spec.channels * sizeof(int16_t);
            const uint32_t chunk = (spec.rate / 100) * frame; // 10 ms
            const pa_buffer_attr attr{(spec.rate / 10) * frame, 4 * chunk, chunk, chunk, UINT32_MAX};
            if (!stream || pa_stream_connect_playback(stream, nullptr, &attr, PA_STREAM_ADJUST_LATENCY,
                                                       nullptr, nullptr) < 0) return failed;
        }
        auto state = pa_stream_get_state(stream);
        if (!PA_STREAM_IS_GOOD(state)) return failed;
        return state == PA_STREAM_READY ? pa_stream_writable_size(stream) : 0;
    }
};
}

struct DesktopAudio::State {
    // Odd generations are enabled. A mute or format change invalidates both
    // the queued samples and the old stream, even across a rapid re-enable.
    std::atomic<uint64_t> generation{0};
    std::atomic<bool> stopping{false};
    const int wake = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    // Each transport owns its write position. The reader never locks the
    // writer, even while copying a whole burst. The window [first, end)
    // advances in samples, always on interleaved frame boundaries.
    std::mutex writer;
    std::atomic<uint64_t> queued{0}, first{0}, end{0};
    std::atomic<uint32_t> sampleRate{0};
    std::atomic<uint8_t> channelCount{0};
    std::array<std::atomic<int16_t>, Samples{}.size()> samples{};

    ~State() { if (wake >= 0) close(wake); }

    void notify() const {
        while (eventfd_write(wake, 1) < 0 && errno == EINTR) {}
    }

    void mute() {
        auto id = generation.load();
        while (id & 1) {
            if (generation.compare_exchange_weak(id, id + 1)) {
                notify();
                return;
            }
        }
    }

    void push(const int16_t *input, size_t count, uint32_t rate, uint16_t channels) {
        auto id = generation.load();
        if (!(id & 1) || rate < 8000 || rate > 96000 || !channels || channels > 2 ||
            !count || count % channels) return;
        // Never wait on a simultaneous callback for the same desktop.
        std::unique_lock lock(writer, std::try_to_lock);
        if (!lock || generation != id) return;
        const auto position = end.load();
        if (queued != id || sampleRate != rate || channelCount != channels) {
            if (!generation.compare_exchange_strong(id, id + 2)) return;
            id += 2;
            first = position;
            sampleRate = rate;
            channelCount = uint8_t(channels);
        }
        const size_t capacity = (rate / 10) * channels;
        const size_t add = std::min(capacity, count);
        // Invalidate overwritten slots before changing them. Publish the new
        // end only after copying every channel of every frame.
        if (position + add - first > capacity) first = position + add - capacity;
        input += count - add;
        for (size_t i = 0; i < add; ++i)
            samples[(position + i) % samples.size()].store(input[i], std::memory_order_release);
        end = position + add;
        queued = id;
        lock.unlock();
        notify();
    }

    size_t take(Samples &out, uint64_t &cursor, size_t bytes, uint8_t channels) const {
        const auto limit = end.load();
        const auto start = std::max(cursor, first.load());
        if (limit <= start) return 0;
        size_t count = std::min<uint64_t>(limit - start, bytes / sizeof(int16_t));
        count -= count % channels;
        for (size_t i = 0; i < count; ++i)
            out[i] = samples[(start + i) % samples.size()].load(std::memory_order_acquire);
        // A burst lapped us during the copy. Its wake will retry at the new head.
        if (first > start) return 0;
        cursor = start + count;
        return count * sizeof(int16_t);
    }

    void run() {
        std::unique_ptr<pa_mainloop, decltype(&pa_mainloop_free)> loop(pa_mainloop_new(), pa_mainloop_free);
        if (!loop) return;
        auto api = pa_mainloop_get_api(loop.get());
        // Coalesce packet arrivals, mute and shutdown in the same poll as
        // PulseAudio. No polling timer and no queued GUI event per packet.
        auto signal = api->io_new(api, wake, PA_IO_EVENT_INPUT,
            [](pa_mainloop_api *, pa_io_event *, int fd, pa_io_event_flags_t, void *) {
                eventfd_t value;
                while (eventfd_read(fd, &value) < 0 && errno == EINTR) {}
            }, nullptr);
        if (!signal) return;
        using Clock = std::chrono::steady_clock;
        Clock::time_point retry{};
        Output output;
        Samples block;
        uint64_t current = 0, cursor = 0;
        pa_sample_spec format{};
        while (!stopping && pa_mainloop_iterate(loop.get(), 1, nullptr) >= 0) {
            const auto id = generation.load();
            if (stopping) break;
            if (current != id) {
                output.reset();
                retry = {};
                if (queued != id) continue;
                format = {PA_SAMPLE_S16NE, sampleRate.load(), channelCount.load()};
                cursor = first.load();
                if (generation != id) continue;
                current = id;
            }
            if (!(id & 1)) continue;
            if (Clock::now() >= retry) {
                const auto room = output.writable(api, format);
                if (room != failed) {
                    if (!room) continue;
                    const auto bytes = take(block, cursor, room, format.channels);
                    if (!bytes || generation != id) continue;
                    if (pa_stream_write(output.stream, block.data(), bytes, nullptr, 0, PA_SEEK_RELATIVE) >= 0)
                        continue;
                }
                output.reset();
                retry = Clock::now() + std::chrono::seconds(1);
            }
            // Drop audio from a failed device and its retry interval. A new
            // playback generation can start immediately on the next wake.
            cursor = end.load();
        }
        api->io_free(signal);
    }
};

DesktopAudio::DesktopAudio() : state(std::make_shared<State>()) {}

DesktopAudio::~DesktopAudio() {
    if (!started) return;
    state->stopping = true;
    state->mute();
    state->notify();
}

void DesktopAudio::setEnabled(bool enabled) {
    if (!enabled) return state->mute();
    if (!started) {
        if (state->wake < 0) return;
        // The worker owns its state through teardown. The GUI never joins
        // a thread that may be inside an audio backend.
        std::thread([s = state] { s->run(); }).detach();
        started = true;
    }
    state->generation.fetch_or(1);
}

bool DesktopAudio::enabled() const {
    return state->generation.load() & 1;
}

void DesktopAudio::append(const int16_t *samples, size_t count, uint32_t rate, uint16_t channels) {
    if (!samples) return state->mute();
    state->push(samples, count, rate, channels);
}
