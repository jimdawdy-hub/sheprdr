#pragma once
#include <QImage>
#include <memory>

struct VideoDecoder {
    virtual ~VideoDecoder() = default;
    virtual QImage decode(QByteArrayView data) = 0;
};

std::unique_ptr<VideoDecoder> createDecoder();
