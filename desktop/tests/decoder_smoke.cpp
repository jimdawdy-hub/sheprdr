#include "video.h"
#include <QFile>
#include <cstdio>
extern "C" {
#include <libavutil/hwcontext.h>
}

// Inject only a download error, after a real hardware frame has been read.
static bool failTransfer = false;
static int transfers = 0;
extern "C" int __real_av_hwframe_transfer_data(AVFrame *, const AVFrame *, int);
extern "C" int __wrap_av_hwframe_transfer_data(AVFrame *dst, const AVFrame *src, int flags) {
    ++transfers;
    if (failTransfer) return AVERROR(EIO);
    return __real_av_hwframe_transfer_data(dst, src, flags);
}

int main(int argc, char **argv) {
    if (argc < 2 || argc > 3) return 2;
    QFile sample(argv[1]);
    if (!sample.open(QIODevice::ReadOnly)) return 2;
    auto bytes = sample.readAll();
    try {
        auto decoder = createDecoder();
        for (int i = 0; i < 3; ++i) {
            auto frame = decoder->decode(bytes);
            if (frame.isNull()) return 3;
            auto pixel = frame.pixelColor(frame.width() - 1, frame.height() - 1);
            if (pixel.red() < 235 || pixel.blue() > 20 || pixel.green() > 20) return 4;
            auto name = decoder->name();
            std::printf("%dx%d %s\n", frame.width(), frame.height(), qPrintable(name));
            if (i == 0) {
                if (argc == 3 && name != QString::fromLatin1(argv[2])) return 5;
                if ((name != "Software") != (transfers == 1)) return 6;
                failTransfer = true;
            } else if (name != "Software" || (transfers != 0 && transfers != 2)) {
                return 7;
            }
        }
    } catch (const QString &error) {
        qWarning("%s", qPrintable(error));
        return 8;
    }
}
