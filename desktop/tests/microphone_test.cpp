#include <QElapsedTimer>
#include <QTest>
#include "linux/capture.h"
#include <pulse/pulseaudio.h>
#include <array>
#include <numeric>
#include <thread>

// Replace only the PulseAudio connection, operations and stream. The real main
// loop still handles polling, but the test executable cannot open a microphone.
struct pa_context {};
struct pa_operation {};
struct pa_stream {};

namespace {
pa_context context;
pa_operation operation;
pa_stream stream;

struct SoundServer {
    uint32_t index = 42;
    const char *name = "usb.mic";
    uint32_t monitor = PA_INVALID_INDEX;
    uint32_t actualIndex = index;
    const char *actualName = name;
    pa_sample_spec format{};
    pa_stream_flags_t flags{};
    QByteArray requested;
    int opens = 0;
    int drops = 0;
    bool started = false;
    bool disconnected = false;
    bool stalled = false;
    pa_context_subscribe_cb_t event = nullptr;
    void *eventData = nullptr;
    std::array<int16_t, 10001> samples{};
} server;
}

pa_context *pa_context_new(pa_mainloop_api *, const char *) { return &context; }
int pa_context_connect(pa_context *, const char *, pa_context_flags_t, const pa_spawn_api *) { return 0; }
pa_context_state_t pa_context_get_state(const pa_context *) {
    return server.stalled ? PA_CONTEXT_CONNECTING : PA_CONTEXT_READY;
}
void pa_context_set_subscribe_callback(pa_context *, pa_context_subscribe_cb_t callback, void *data) {
    server.event = callback;
    server.eventData = data;
}
pa_operation *pa_context_subscribe(pa_context *c, pa_subscription_mask_t mask,
                                  pa_context_success_cb_t callback, void *data) {
    if (!(mask & PA_SUBSCRIPTION_MASK_SOURCE))
        return nullptr;
    if (callback)
        callback(c, 1, data);
    return &operation;
}
void pa_context_disconnect(pa_context *) {}
void pa_context_unref(pa_context *) {}
pa_operation_state_t pa_operation_get_state(const pa_operation *) { return PA_OPERATION_DONE; }
void pa_operation_unref(pa_operation *) {}
void pa_operation_cancel(pa_operation *) {}

pa_operation *pa_context_get_source_info_list(pa_context *c, pa_source_info_cb_t callback, void *data) {
    pa_source_info info{};
    info.name = "output.monitor";
    info.monitor_of_sink = 7;
    callback(c, &info, 0, data);
    info.name = "default";
    info.index = 1;
    info.monitor_of_sink = PA_INVALID_INDEX;
    callback(c, &info, 0, data);
    info.name = server.name;
    info.index = server.index;
    info.description = "USB microphone";
    info.monitor_of_sink = server.monitor;
    callback(c, &info, 0, data);
    callback(c, nullptr, 1, data);
    return &operation;
}

pa_stream *pa_stream_new(pa_context *, const char *, const pa_sample_spec *spec, const pa_channel_map *) {
    server.format = *spec;
    ++server.opens;
    return &stream;
}
int pa_stream_connect_record(pa_stream *, const char *device, const pa_buffer_attr *, pa_stream_flags_t flags) {
    server.requested = device;
    server.flags = flags;
    server.started = !(flags & PA_STREAM_START_CORKED);
    return 0;
}
pa_stream_state_t pa_stream_get_state(const pa_stream *) { return PA_STREAM_READY; }
const char *pa_stream_get_device_name(const pa_stream *) { return server.actualName; }
uint32_t pa_stream_get_device_index(const pa_stream *) { return server.actualIndex; }
pa_operation *pa_stream_cork(pa_stream *s, int cork, pa_stream_success_cb_t callback, void *data) {
    server.started = !cork;
    if (callback)
        callback(s, 1, data);
    return &operation;
}
int pa_stream_peek(pa_stream *, const void **data, size_t *size) {
    if (!server.started || server.drops > 2)
        return -1;
    // First a gap (must be dropped), then a fragment larger than two RDP buffers.
    *data = server.drops ? server.samples.data() : nullptr;
    *size = server.drops ? sizeof(server.samples) : 128;
    return 0;
}
int pa_stream_drop(pa_stream *) { ++server.drops; return 0; }
int pa_stream_disconnect(pa_stream *) { server.disconnected = true; return 0; }
void pa_stream_unref(pa_stream *) {}

class MicrophoneTest : public QObject {
    Q_OBJECT
private slots:
    void init() {
        server = {};
        std::iota(server.samples.begin(), server.samples.end(), -5000);
    }

    void listingExcludesMonitorsAndNeverRecords() {
        const auto devices = microphones({});
        QCOMPARE(devices.size(), 2);
        QCOMPARE(devices[0].label, QStringLiteral("default"));
        QCOMPARE(devices[1].label, QStringLiteral("USB microphone"));
        QVERIFY(!devices[1].id.isEmpty());
        QVERIFY(devices[0].id != devices[1].id);
        QCOMPARE(server.opens, 0);
    }

    void staleOrInvalidChoiceNeverOpensAStream() {
        const auto id = microphones({}).value(1).id;
        auto reject = [](const QString &choice) {
            QVERIFY(!recordMicrophone({}, choice, 16000, [](const int16_t *, size_t) {
                QFAIL("Unexpected input");
            }).isEmpty());
            QCOMPARE(server.opens, 0);
        };
        reject({});
        reject(QStringLiteral("@DEFAULT_SOURCE@"));
        ++server.index;
        reject(id);
        --server.index;
        server.name = "other";
        reject(id);
        server.name = "usb.mic";
        server.monitor = 7;
        reject(id);
    }

    void refusesServerFallbackBeforeStarting() {
        const auto id = microphones({}).value(1).id;
        for (bool differentIndex : {true, false}) {
            server.actualIndex = differentIndex ? 1 : 42;
            server.actualName = differentIndex ? "usb.mic" : "default";
            QVERIFY(!recordMicrophone({}, id, 16000, [](const int16_t *, size_t) {
                QFAIL("Audio from another microphone");
            }).isEmpty());
            QVERIFY(!server.started);
        }
    }

    void selectedAudioIsDeliveredInBoundedChunks() {
        const auto id = microphones({}).value(1).id;
        std::stop_source stop;
        size_t received = 0;
        const auto error = recordMicrophone(stop.get_token(), id, 16000, [&](const int16_t *pcm, size_t count) {
            QVERIFY(pcm && count > 0 && count <= 4800);
            QVERIFY(received + count <= server.samples.size());
            QVERIFY(std::equal(pcm, pcm + count, server.samples.data() + received));
            received += count;
            if (received == server.samples.size())
                stop.request_stop();
        });
        QVERIFY2(error.isEmpty(), qPrintable(error));
        QCOMPARE(received, server.samples.size());
        QCOMPARE(server.requested, QByteArray("usb.mic"));
        QVERIFY(server.flags & PA_STREAM_DONT_MOVE);
        QCOMPARE(server.format.format, PA_SAMPLE_S16NE);
        QCOMPARE(server.format.channels, 1);
        QCOMPARE(server.format.rate, 16000u);
        QVERIFY(server.disconnected);
    }

    void stopDiscardsRestOfFragment() {
        const auto id = microphones({}).value(1).id;
        std::stop_source stop;
        int calls = 0;
        const auto error = recordMicrophone(stop.get_token(), id, 48000, [&](const int16_t *, size_t) {
            ++calls;
            stop.request_stop();
        });
        QVERIFY(error.isEmpty());
        QCOMPARE(calls, 1);
        QVERIFY(server.disconnected);
        QVERIFY(microphones(stop.get_token()).isEmpty());
    }

    void cancellationWhileConnectingIsBounded() {
        const auto id = microphones({}).value(1).id;
        server.stalled = true;
        std::stop_source stop;
        std::jthread timer([&] {
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
            stop.request_stop();
        });
        QElapsedTimer elapsed;
        elapsed.start();
        QVERIFY(recordMicrophone(stop.get_token(), id, 16000, [](const int16_t *, size_t) {
            QFAIL("Capture started while connecting");
        }).isEmpty());
        QVERIFY(elapsed.elapsed() < 1000);
        QCOMPARE(server.opens, 0);
    }

    void unplugStopsEvenIfStreamStillReportsReady() {
        const auto id = microphones({}).value(1).id;
        size_t delivered = 0;
        const auto error = recordMicrophone({}, id, 48000, [&](const int16_t *, size_t n) {
            delivered += n;
            if (server.event && delivered == server.samples.size()) {
                const auto unplug = pa_subscription_event_type_t(PA_SUBSCRIPTION_EVENT_SOURCE
                                                                 | PA_SUBSCRIPTION_EVENT_REMOVE);
                server.event(&context, unplug, server.index, server.eventData);
            }
        });
        QVERIFY(!error.isEmpty());
        QCOMPARE(delivered, server.samples.size());
        QVERIFY(server.disconnected);
    }

    void removalStopsBeforeMoreSamples() {
        const auto id = microphones({}).value(1).id;
        int calls = 0;
        const auto error = recordMicrophone({}, id, 48000, [&](const int16_t *, size_t) {
            ++calls;
            server.actualIndex = PA_INVALID_INDEX;
        });
        QVERIFY(!error.isEmpty());
        QVERIFY(calls > 0);
        QCOMPARE(server.drops, 2);
        QVERIFY(server.disconnected);
    }
};

QTEST_APPLESS_MAIN(MicrophoneTest)
#include "microphone_test.moc"
