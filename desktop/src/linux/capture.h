#pragma once

#include <sheprdr_media.h>
#include <QList>
#include <QString>
#include <functional>
#include <stop_token>

struct MediaInput {
    QString id;
    QString label;
};

using AudioSink = std::function<void(const int16_t *, size_t)>;
using VideoSink = std::function<bool(const uint8_t *, size_t, bool)>;

QList<MediaInput> microphones(std::stop_token stop);
QList<MediaInput> cameras(std::stop_token stop);
QString recordMicrophone(std::stop_token stop, const QString &id, uint32_t rate, AudioSink submit);
QString recordCamera(std::stop_token stop, const QString &id, SheprdrCameraFormat format,
                     std::function<bool()> ready, VideoSink submit);
