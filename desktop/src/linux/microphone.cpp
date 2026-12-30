#include "capture.h"

#include <pulse/pulseaudio.h>
#include <algorithm>
#include <chrono>
#include <utility>

namespace {
using Clock = std::chrono::steady_clock;
constexpr auto timeout = std::chrono::seconds(3);

struct Source {
    uint32_t index;
    QByteArray name;
    QString label;

    QString id() const {
        return QString::number(index) + QLatin1Char('/') + QString::fromLatin1(name);
    }
};

struct Pulse {
    explicit Pulse(std::stop_token token) : stop(token) {}

    std::stop_token stop;
    Clock::time_point deadline = Clock::now() + timeout;
    pa_mainloop *loop = pa_mainloop_new();
    pa_context *context = loop ? pa_context_new(pa_mainloop_get_api(loop), "Sheprdr") : nullptr;
    pa_stream *stream = nullptr;
    QList<Source> sources;
    bool listed = false;
    uint32_t watched = PA_INVALID_INDEX;

    ~Pulse() {
        if (stream) {
            pa_stream_disconnect(stream);
            pa_stream_unref(stream);
        }
        if (context) {
            pa_context_disconnect(context);
            pa_context_unref(context);
        }
        if (loop)
            pa_mainloop_free(loop);
    }

    bool poll() {
        // Pulse takes microseconds. Even a stalled server must let the worker stop.
        return !stop.stop_requested() && Clock::now() < deadline
            && PA_CONTEXT_IS_GOOD(pa_context_get_state(context))
            && (!stream || PA_STREAM_IS_GOOD(pa_stream_get_state(stream)))
            && pa_mainloop_prepare(loop, 20000) >= 0 && pa_mainloop_poll(loop) >= 0
            && pa_mainloop_dispatch(loop) >= 0;
    }

    bool wait(pa_operation *op) {
        if (!op)
            return false;
        while (pa_operation_get_state(op) == PA_OPERATION_RUNNING) {
            if (!poll()) {
                pa_operation_cancel(op);
                break;
            }
        }
        const bool done = pa_operation_get_state(op) == PA_OPERATION_DONE;
        pa_operation_unref(op);
        return done && !stop.stop_requested();
    }

    bool list() {
        if (!context || pa_context_connect(context, nullptr, PA_CONTEXT_NOAUTOSPAWN, nullptr) < 0)
            return false;
        while (pa_context_get_state(context) != PA_CONTEXT_READY)
            if (!poll())
                return false;

        const auto collect = [](pa_context *, const pa_source_info *info, int end, void *data) {
            auto &pulse = *static_cast<Pulse *>(data);
            if (end) {
                pulse.listed = end > 0;
                return;
            }
            if (!info || !info->name || !*info->name || *info->name == '@'
                || info->index == PA_INVALID_INDEX || info->monitor_of_sink != PA_INVALID_INDEX)
                return;
            const auto label = info->description && *info->description ? info->description : info->name;
            pulse.sources.append({info->index, info->name, QString::fromUtf8(label)});
        };
        return wait(pa_context_get_source_info_list(context, collect, this)) && listed;
    }

    bool selected(const Source &source) const {
        return watched == source.index && pa_stream_get_state(stream) == PA_STREAM_READY
            && pa_stream_get_device_index(stream) == source.index
            && source.name == pa_stream_get_device_name(stream);
    }

    bool start(const Source &source, const pa_sample_spec &format) {
        // PipeWire can leave the stream ready but silent after an unplug.
        watched = source.index;
        const auto changed = [](pa_context *, pa_subscription_event_type_t event, uint32_t index, void *data) {
            auto &pulse = *static_cast<Pulse *>(data);
            if (event == (PA_SUBSCRIPTION_EVENT_SOURCE | PA_SUBSCRIPTION_EVENT_REMOVE)
                && index == pulse.watched)
                pulse.watched = PA_INVALID_INDEX;
        };
        pa_context_set_subscribe_callback(context, changed, this);
        const auto confirm = [](auto *, int success, void *data) {
            *static_cast<bool *>(data) = success;
        };
        bool subscribed = false;
        if (!wait(pa_context_subscribe(context, PA_SUBSCRIPTION_MASK_SOURCE, confirm, &subscribed))
            || !subscribed || watched == PA_INVALID_INDEX)
            return false;

        stream = pa_stream_new(context, "Microphone", &format, nullptr);
        // Open paused until the server confirms the exact device the user chose.
        const auto flags = pa_stream_flags_t(PA_STREAM_DONT_MOVE | PA_STREAM_START_CORKED
                                             | PA_STREAM_ADJUST_LATENCY);
        const auto fragment = static_cast<uint32_t>(pa_usec_to_bytes(20000, &format));
        const pa_buffer_attr buffer{UINT32_MAX, UINT32_MAX, UINT32_MAX, UINT32_MAX, fragment};
        if (!stream || pa_stream_connect_record(stream, source.name.constData(), &buffer, flags) < 0)
            return false;
        while (pa_stream_get_state(stream) != PA_STREAM_READY)
            if (!poll())
                return false;
        if (stop.stop_requested() || !selected(source))
            return false;
        bool started = false;
        return wait(pa_stream_cork(stream, 0, confirm, &started)) && started;
    }

    void read(const Source &source, const AudioSink &submit) {
        constexpr size_t limit = SHEPRDR_MEDIA_MAX_AUDIO_BYTES / sizeof(int16_t);
        while (!stop.stop_requested() && selected(source)) {
            const void *data = nullptr;
            size_t bytes = 0;
            if (pa_stream_peek(stream, &data, &bytes) < 0 || bytes % sizeof(int16_t))
                return;
            if (!bytes) {
                if (!poll())
                    return;
                continue;
            }
            // Pulse can report a gap with a byte count but no samples. Drop it too.
            if (data) {
                deadline = Clock::now() + timeout;
                const auto *pcm = static_cast<const int16_t *>(data);
                const size_t count = bytes / sizeof(int16_t);
                for (size_t i = 0; i < count && !stop.stop_requested(); i += limit)
                    submit(pcm + i, std::min(limit, count - i));
            }
            if (pa_stream_drop(stream) < 0)
                return;
        }
    }
};
}

QList<MediaInput> microphones(std::stop_token stop) {
    QList<MediaInput> devices;
    if (stop.stop_requested())
        return devices;
    Pulse pulse(stop);
    if (pulse.list())
        for (const auto &source : std::as_const(pulse.sources))
            devices.append({source.id(), source.label});
    return devices;
}

QString recordMicrophone(std::stop_token stop, const QString &id, uint32_t rate, AudioSink submit) {
    if (stop.stop_requested())
        return {};
    const pa_sample_spec format{PA_SAMPLE_S16NE, rate, 1};
    if (!pa_sample_spec_valid(&format) || !submit)
        return QStringLiteral("Unsupported microphone format. Reconnect and try again.");

    Pulse pulse(stop);
    if (pulse.list()) {
        for (const auto &source : std::as_const(pulse.sources)) {
            if (source.id() == id) {
                if (pulse.start(source, format))
                    pulse.read(source, submit);
                break;
            }
        }
    }
    return stop.stop_requested() ? QString{} :
        QStringLiteral("Microphone unavailable. Check the connection and select it again.");
}
