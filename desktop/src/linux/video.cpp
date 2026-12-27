#include "video.h"
extern "C" {
#include <libavcodec/avcodec.h>
#include <libswscale/swscale.h>
}

namespace {
class Decoder final : public VideoDecoder {
public:
    ~Decoder() override {
        avcodec_free_context(&context);
        av_frame_free(&frame);
        av_packet_free(&packet);
        sws_freeContext(convert);
    }

    void open() {
        auto codec = avcodec_find_decoder(AV_CODEC_ID_H264);
        context = avcodec_alloc_context3(codec);
        if (!codec || !context || !frame || !packet) throw QString("H.264 decoder unavailable.");
        context->max_pixels = 8192 * 8192;
        context->thread_count = 2;
        context->thread_type = FF_THREAD_SLICE;
        context->flags |= AV_CODEC_FLAG_LOW_DELAY;
        if (avcodec_open2(context, codec, nullptr) < 0) throw QString("Cannot open H.264 decoder.");
    }

    QImage decode(QByteArrayView data) override {
        // Annex B access units from the helper lack FFmpeg's required padding.
        if (data.empty() || data.size() > INT_MAX || av_new_packet(packet, int(data.size())) < 0) return {};
        memcpy(packet->data, data.data(), data.size());
        int sent = avcodec_send_packet(context, packet);
        av_packet_unref(packet);
        if (sent < 0) return {};
        QImage latest;
        while (avcodec_receive_frame(context, frame) == 0) {
            const int w = frame->width, h = frame->height;
            if (w <= 0 || h <= 0 || w > 8192 || h > 8192) return {};
            convert = sws_getCachedContext(convert, w, h, AVPixelFormat(frame->format), w, h,
                                           AV_PIX_FMT_BGRA, SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
            if (!convert) throw QString("Cannot convert the video format.");
            // Let FFmpeg pad each row for vectorized stores, including the last row.
            auto rgb = av_frame_alloc();
            if (!rgb) throw QString("Cannot allocate a video frame.");
            rgb->format = AV_PIX_FMT_BGRA;
            rgb->width = w;
            rgb->height = h;
            if (av_frame_get_buffer(rgb, 64) < 0) {
                av_frame_free(&rgb);
                throw QString("Cannot allocate video pixels.");
            }
            QImage image(rgb->data[0], w, h, rgb->linesize[0], QImage::Format_RGB32, [](void *ptr) {
                auto output = static_cast<AVFrame *>(ptr);
                av_frame_free(&output);
            }, rgb);
            if (sws_scale(convert, frame->data, frame->linesize, 0, h, rgb->data, rgb->linesize) != h) return {};
            latest = std::move(image);
        }
        return latest;
    }

private:
    AVCodecContext *context = nullptr;
    AVFrame *frame = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    SwsContext *convert = nullptr;
};
}

std::unique_ptr<VideoDecoder> createDecoder() {
    auto decoder = std::make_unique<Decoder>();
    decoder->open();
    return decoder;
}
