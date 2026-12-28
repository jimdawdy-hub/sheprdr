#include "audio.h"
#include <QMutex>
#include <QSemaphore>
#include <QTest>
#include <pulse/pulseaudio.h>
#include <atomic>
#include <thread>

// Use the real libpulse event loop, but replace its server and playback
// endpoints in this executable. No sound server or device is opened.
struct pa_context {};
struct pa_stream { pa_sample_spec spec; };

namespace {
struct Sink {
    QMutex mutex;
    QList<int16_t> samples;
    std::atomic<int> contexts{0}, opens{0}, closes{0}, polls{0};
    std::atomic<size_t> room{0};
    std::atomic<bool> pause{false}, timedOut{false}, badWrite{false}, failPoll{false};
    QSemaphore waiting, resume;
    pa_sample_spec spec{};
    pa_buffer_attr buffer{};
    std::thread::id worker;

    QList<int16_t> played() {
        QMutexLocker lock(&mutex);
        return samples;
    }
} sink;
}

extern "C" {
pa_context *pa_context_new(pa_mainloop_api *, const char *) {
    ++sink.contexts;
    return new pa_context;
}
int pa_context_connect(pa_context *, const char *, pa_context_flags_t, const pa_spawn_api *) { return 0; }
pa_context_state_t pa_context_get_state(const pa_context *) { return PA_CONTEXT_READY; }
void pa_context_disconnect(pa_context *) {}
void pa_context_unref(pa_context *context) {
    delete context;
    --sink.contexts;
}
pa_stream *pa_stream_new(pa_context *, const char *, const pa_sample_spec *spec, const pa_channel_map *) {
    return new pa_stream{*spec};
}
int pa_stream_connect_playback(pa_stream *stream, const char *, const pa_buffer_attr *buffer,
                               pa_stream_flags_t, const pa_cvolume *, pa_stream *) {
    QMutexLocker lock(&sink.mutex);
    sink.worker = std::this_thread::get_id();
    sink.spec = stream->spec;
    if (buffer) sink.buffer = *buffer;
    ++sink.opens;
    return 0;
}
pa_stream_state_t pa_stream_get_state(const pa_stream *) { return PA_STREAM_READY; }
size_t pa_stream_writable_size(const pa_stream *) {
    if (sink.pause.exchange(false)) {
        sink.waiting.release();
        if (!sink.resume.tryAcquire(1, 3000)) sink.timedOut = true;
    }
    const auto available = sink.failPoll.exchange(false) ? size_t(-1) : sink.room.load();
    ++sink.polls;
    return available;
}
int pa_stream_write(pa_stream *stream, const void *data, size_t bytes, pa_free_cb_t,
                    int64_t, pa_seek_mode_t) {
    QMutexLocker lock(&sink.mutex);
    if (bytes > sink.room || !bytes || bytes % (sizeof(int16_t) * stream->spec.channels)) {
        sink.badWrite = true;
        return -1;
    }
    sink.room -= bytes;
    auto input = static_cast<const int16_t *>(data);
    for (size_t i = 0; i < bytes / sizeof(int16_t); ++i) sink.samples << input[i];
    return 0;
}
int pa_stream_disconnect(pa_stream *) { ++sink.closes; return 0; }
void pa_stream_unref(pa_stream *stream) { delete stream; }
}

class AudioTest : public QObject {
    Q_OBJECT
private slots:
    void init() {
        sink.samples.clear();
        sink.opens = sink.closes = sink.polls = 0;
        sink.pause = sink.timedOut = sink.badWrite = sink.failPoll = false;
        sink.room = 0;
    }

    void cleanup() {
        QTRY_COMPARE_WITH_TIMEOUT(sink.contexts.load(), 0, 1500);
        QCOMPARE(sink.opens.load(), sink.closes.load());
        QVERIFY(!sink.badWrite);
        QVERIFY(!sink.timedOut);
    }

    void mutedUntilEnabledAndCopiesBorrowedStereo() {
        DesktopAudio audio;
        QVERIFY(!audio.enabled());
        int16_t packet[] = {123, -456};
        audio.append(packet, 2, 44100, 2);
        audio.setEnabled(true);
        QVERIFY(audio.enabled());
        audio.append(packet, 2, 44100, 2);
        packet[0] = 42;
        QTRY_VERIFY_WITH_TIMEOUT(sink.polls.load() > 0, 1000);
        audio.setEnabled(true);
        sink.room = 8;
        audio.append(packet, 2, 44100, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), QList<int16_t>({123, -456, 42, -456}), 1000);
        QCOMPARE(sink.opens.load(), 1);
        QCOMPARE(sink.spec.format, PA_SAMPLE_S16NE);
        QCOMPARE(sink.spec.rate, 44100u);
        QCOMPARE(sink.spec.channels, 2);
        QVERIFY(sink.worker != std::this_thread::get_id());
    }

    void newestFrames_data() {
        QTest::addColumn<int>("rate");
        QTest::addColumn<int>("channels");
        QTest::newRow("mono") << 8000 << 1;
        QTest::newRow("stereo") << 96000 << 2;
        QTest::newRow("whole frames") << 22055 << 2;
    }

    void newestFrames() {
        QFETCH(int, rate);
        QFETCH(int, channels);
        DesktopAudio audio;
        audio.setEnabled(true);
        const int capacity = rate / 10 * channels;
        QList<int16_t> packet(capacity + 20);
        for (int i = 0; i < packet.size(); ++i) packet[i] = int16_t(i);
        audio.append(packet.constData(), packet.size(), rate, channels);
        QTRY_VERIFY_WITH_TIMEOUT(sink.polls.load() > 0, 1000);
        QVERIFY(sink.buffer.maxlength > 0 && sink.buffer.maxlength <= capacity * sizeof(int16_t));
        QVERIFY(sink.buffer.tlength > 0 && sink.buffer.tlength <= sink.buffer.maxlength);
        const int16_t tail[] = {-2, -1};
        sink.room = 65536;
        audio.append(tail, 2, rate, channels);
        auto expected = packet.last(capacity - 2);
        expected << -2 << -1;
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), expected, 1000);
    }

    void invalidInputDoesNotChangeFormatOrQueue() {
        DesktopAudio audio;
        audio.setEnabled(true);
        const int16_t packet[] = {7, 8, 9};
        audio.append(packet, 2, 48000, 2);
        QTRY_VERIFY_WITH_TIMEOUT(sink.polls.load() > 0, 1000);
        audio.append(packet, 2, 7999, 1);
        audio.append(packet, 2, 96001, 1);
        audio.append(packet, 2, 48000, 0);
        audio.append(packet, 3, 48000, 3);
        audio.append(packet, 3, 48000, 2);
        audio.append(packet, 0, 44100, 1);
        sink.room = 64;
        audio.append(packet + 1, 2, 48000, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), QList<int16_t>({7, 8, 8, 9}), 1000);
        QCOMPARE(sink.opens.load(), 1);
    }

    void partialWritesAndFormatChanges() {
        DesktopAudio audio;
        audio.setEnabled(true);
        const int16_t packet[] = {1, 2, 3, 4, 5, 6};
        sink.room = 7;
        audio.append(packet, 6, 48000, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), QList<int16_t>({1, 2}), 1000);
        sink.room = 4;
        audio.append(packet, 2, 48000, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), QList<int16_t>({1, 2, 3, 4}), 1000);
        sink.room = 4;
        audio.append(packet, 2, 44100, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), QList<int16_t>({1, 2, 3, 4, 1, 2}), 1000);
        sink.room = 2;
        audio.append(packet + 5, 1, 44100, 1);
        QTRY_COMPARE_WITH_TIMEOUT(sink.played().last(), int16_t(6), 1000);
        QCOMPARE(sink.opens.load(), 3);
        QCOMPARE(sink.closes.load(), 2);
    }

    void concurrentDrainKeepsAllFramesWithinBudget() {
        DesktopAudio audio;
        audio.setEnabled(true);
        QList<int16_t> frames(4800 * 2);
        for (int i = 0; i < frames.size(); ++i) frames[i] = int16_t(i);
        sink.room = frames.size() * sizeof(int16_t);
        std::thread([&] {
            for (int i = 0; i < frames.size(); i += 2)
                audio.append(frames.constData() + i, 2, 48000, 2);
        }).join();
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), frames, 1000);
    }

    void stalledDeviceDoesNotBlockMuteOrTransportExit() {
        DesktopAudio audio;
        audio.setEnabled(true);
        sink.pause = true;
        const int16_t packet[] = {10, 20, 30, 40};
        std::thread([&] { audio.append(packet, 2, 48000, 2); }).join();
        QVERIFY(sink.waiting.tryAcquire(1, 1000));
        audio.setEnabled(false);
        audio.append(packet, 2, 48000, 2);
        audio.setEnabled(true);
        sink.room = 32;
        std::thread([&] { audio.append(packet + 2, 2, 48000, 2); }).join();
        sink.resume.release();
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), QList<int16_t>({30, 40}), 1000);
        QCOMPARE(sink.closes.load(), 1);
        std::thread([&] { audio.append(nullptr, 0, 0, 0); }).join();
        QVERIFY(!audio.enabled());
        audio.append(packet, 2, 48000, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.closes.load(), 2, 1000);
        QCOMPARE(sink.played(), QList<int16_t>({30, 40}));
    }

    void deviceFailureStartsFresh_data() {
        QTest::addColumn<bool>("mute");
        QTest::newRow("unmute") << true;
        QTest::newRow("automatic retry") << false;
    }

    void deviceFailureStartsFresh() {
        QFETCH(bool, mute);
        DesktopAudio audio;
        audio.setEnabled(true);
        const int16_t packet[] = {1, 2, 3, 4};
        sink.failPoll = true;
        audio.append(packet, 2, 48000, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.closes.load(), 1, 1000);
        if (mute) {
            audio.setEnabled(false);
            audio.setEnabled(true);
        }
        sink.room = 16;
        // Explicit unmute must work on the first packet. During automatic
        // recovery keep feeding fresh audio while the server is unavailable.
        for (int i = 0; i < (mute ? 1 : 40) && sink.played().isEmpty(); ++i) {
            audio.append(packet + 2, 2, 48000, 2);
            QTest::qWait(50);
        }
        QTRY_VERIFY_WITH_TIMEOUT(!sink.played().isEmpty(), 1000);
        QCOMPARE(sink.played().first(2), QList<int16_t>({3, 4}));
    }

    void mutingOneDesktopLeavesTheOtherPlaying() {
        DesktopAudio first, second;
        first.setEnabled(true);
        second.setEnabled(true);
        const int16_t packet[] = {1, 2, 3, 4};
        first.append(packet, 2, 48000, 2);
        second.append(packet + 2, 2, 48000, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.opens.load(), 2, 1000);
        first.setEnabled(false);
        QTRY_COMPARE_WITH_TIMEOUT(sink.closes.load(), 1, 1000);
        QVERIFY(second.enabled());
        sink.room = 16;
        second.append(packet, 2, 48000, 2);
        QTRY_COMPARE_WITH_TIMEOUT(sink.played(), QList<int16_t>({3, 4, 1, 2}), 1000);
        QCOMPARE(sink.opens.load(), 2);
    }

    void destroyingDuringStallDoesNotWaitOrReplay() {
        sink.pause = true;
        sink.room = 16;
        {
            DesktopAudio audio;
            audio.setEnabled(true);
            const int16_t packet[] = {5, 6};
            audio.append(packet, 2, 48000, 2);
            QVERIFY(sink.waiting.tryAcquire(1, 1000));
        }
        sink.resume.release();
        QTRY_COMPARE_WITH_TIMEOUT(sink.closes.load(), 1, 1000);
        QVERIFY(sink.played().isEmpty());
    }
};
QTEST_GUILESS_MAIN(AudioTest)
#include "audio_test.moc"
