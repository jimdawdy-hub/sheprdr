#pragma once

#include "capture.h"
#include <QByteArrayView>
#include <chrono>
#include <linux/videodev2.h>

struct AVCodecContext;
struct AVFrame;
struct AVPacket;
struct SwsContext;

namespace camera {

struct Device {
    MediaInput input;
    QString path;
};

QList<Device> devices(std::stop_token stop, const QString &directory);
bool waitForFrame(std::stop_token stop, int fd);

class Encoder {
    Q_DISABLE_COPY_MOVE(Encoder)
public:
    using Clock = std::chrono::steady_clock;
    Encoder(std::stop_token stop, std::function<bool()> ready, VideoSink submit);
    ~Encoder();
    QString open(v4l2_pix_format source, SheprdrCameraFormat target);
    QString push(QByteArrayView bytes, Clock::time_point now);

private:
    std::stop_token stop;
    std::function<bool()> ready;
    VideoSink submit;
    v4l2_pix_format source{};
    AVCodecContext *decoder = nullptr;
    AVCodecContext *encoder = nullptr;
    AVFrame *input = nullptr;
    AVFrame *output = nullptr;
    AVPacket *packet = nullptr;
    SwsContext *scaler = nullptr;
    Clock::time_point nextFrame{}, nextKey{};
    Clock::duration interval{};
    bool forceKey = true;
};

} // namespace camera
