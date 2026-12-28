#pragma once
#include <QImage>
#include <optional>
#include <utility>

// All times are monotonic milliseconds within one connection.
class DesktopWatchdog {
public:
    enum class Mode { Off, Idle, Change };
    Mode mode() const { return watch; }

    void arm(Mode next, qint64 now, const QImage &frame, bool streaming) {
        // The picture may have changed between the last tick and the click.
        watch = Mode::Off;
        if (frame.isNull()) previous.reset();
        else observe(now, frame, streaming);
        armed = now;
        watch = next;
    }

    Mode observe(qint64 now, const QImage &frame, bool streaming) {
        if (frame.isNull()) return Mode::Off;
        // RDP presents a new frame only on damage. Sunshine can send the
        // same picture repeatedly, so compare its visible contents.
        const auto value = streaming ? fingerprint(frame) : quint64(frame.cacheKey());
        const bool changed = previous && *previous != value;
        if (!previous || changed) lastChange = now;
        previous = value;
        if ((watch == Mode::Change && changed) ||
            (watch == Mode::Idle && now - qMax(lastChange, armed) >= 30000))
            return std::exchange(watch, Mode::Off);
        return Mode::Off;
    }

    QString activity(qint64 now) const {
        auto seconds = (now - lastChange) / 1000;
        if (!previous || seconds < 30) return "Active";
        return seconds < 60 ? QString("Idle %1s").arg(seconds) : QString("Idle %1m").arg(seconds / 60);
    }

private:
    static quint64 fingerprint(const QImage &image) {
        // Like the Mac client, sample up to 96 x 54 quantized luma values.
        auto hash = qHashMulti(0, image.width(), image.height());
        for (int y = 0; y < image.height(); y += (image.height() + 53) / 54) {
            for (int x = 0; x < image.width(); x += (image.width() + 95) / 96) {
                auto pixel = image.pixel(x, y);
                hash = qHashMulti(hash, (qRed(pixel) + 2 * qGreen(pixel) + qBlue(pixel)) >> 5);
            }
        }
        return hash;
    }

    Mode watch = Mode::Off;
    qint64 armed = 0, lastChange = 0;
    std::optional<quint64> previous;
};
