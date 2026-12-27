#include "video.h"
#include <QDir>
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libswscale/swscale.h>
}

namespace {
class Decoder final : public VideoDecoder {
public:
    ~Decoder() override {
        avcodec_free_context(&context);
        av_frame_free(&frame);
        av_frame_free(&download);
        av_packet_free(&packet);
        sws_freeContext(convert);
    }

    void open() {
        if (!codec || !frame || !download || !packet) throw QString("H.264 decoder unavailable.");
        if (QFileInfo::exists("/dev/nvidiactl") && start(AV_HWDEVICE_TYPE_CUDA)) return;
        const auto devices = QDir("/dev/dri").entryInfoList({"renderD*"}, QDir::System | QDir::Readable);
        for (const auto &device : devices) {
            if (start(AV_HWDEVICE_TYPE_VAAPI, device.filePath().toLocal8Bit().constData())) return;
        }
        software();
    }

    QString name() const override {
        if (format == AV_PIX_FMT_CUDA) return QStringLiteral("NVIDIA NVDEC");
        if (format == AV_PIX_FMT_VAAPI) return QStringLiteral("VA-API");
        return QStringLiteral("Software");
    }

    QImage decode(QByteArrayView data) override {
        // Annex B access units from the helper lack FFmpeg's required padding.
        if (data.empty() || data.size() > INT_MAX || av_new_packet(packet, int(data.size())) < 0) return {};
        memcpy(packet->data, data.data(), data.size());
        QImage latest;
        if (!read(latest) && format != AV_PIX_FMT_NONE) {
            // Retry this access unit. A dependent frame may still need a new
            // keyframe, which the stream requests on an empty result.
            software();
            latest = {};
            read(latest);
        }
        av_packet_unref(packet);
        return latest;
    }

private:
    bool start(AVHWDeviceType type, const char *device = nullptr) {
        av_frame_unref(frame);
        av_frame_unref(download);
        avcodec_free_context(&context);
        context = avcodec_alloc_context3(codec);
        if (!context) throw QString("Cannot allocate H.264 decoder.");
        context->max_pixels = 8192 * 8192;
        context->flags |= AV_CODEC_FLAG_LOW_DELAY;
        format = AV_PIX_FMT_NONE;
        if (type == AV_HWDEVICE_TYPE_NONE) {
            context->thread_count = 2;
            context->thread_type = FF_THREAD_SLICE;
        } else {
            for (int i = 0; auto config = avcodec_get_hw_config(codec, i); ++i) {
                if (config->device_type == type &&
                    (config->methods & AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX)) {
                    format = config->pix_fmt;
                    break;
                }
            }
            if (format == AV_PIX_FMT_NONE ||
                av_hwdevice_ctx_create(&context->hw_device_ctx, type, device, nullptr, 0) < 0)
                return false;
            context->thread_count = 1;
            context->opaque = this;
            context->get_format = [](AVCodecContext *ctx, const AVPixelFormat *formats) {
                auto preferred = static_cast<Decoder *>(ctx->opaque)->format;
                for (; *formats != AV_PIX_FMT_NONE; ++formats) {
                    if (*formats == preferred) return preferred;
                }
                return AV_PIX_FMT_NONE;
            };
        }
        return avcodec_open2(context, codec, nullptr) >= 0;
    }

    void software() {
        if (!start(AV_HWDEVICE_TYPE_NONE)) throw QString("Cannot open H.264 decoder.");
    }

    bool read(QImage &latest) {
        if (avcodec_send_packet(context, packet) < 0) return false;
        int result;
        while ((result = avcodec_receive_frame(context, frame)) == 0) {
            if (frame->width <= 0 || frame->height <= 0 || frame->width > 8192 || frame->height > 8192)
                return false;
            if (format != AV_PIX_FMT_NONE) {
                av_frame_unref(download);
                if (frame->format != format || !frame->hw_frames_ctx ||
                    av_hwframe_transfer_data(download, frame, 0) < 0) return false;
                latest = toImage(download);
            } else {
                latest = toImage(frame);
            }
            if (latest.isNull()) return false;
        }
        return result == AVERROR(EAGAIN);
    }

    QImage toImage(const AVFrame *source) {
        const int w = source->width, h = source->height;
        convert = sws_getCachedContext(convert, w, h, AVPixelFormat(source->format), w, h,
                                       AV_PIX_FMT_BGRA, SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
        if (!convert) return {};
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
        if (sws_scale(convert, source->data, source->linesize, 0, h, rgb->data, rgb->linesize) != h) return {};
        return image;
    }

    const AVCodec *codec = avcodec_find_decoder(AV_CODEC_ID_H264);
    AVCodecContext *context = nullptr;
    AVPixelFormat format = AV_PIX_FMT_NONE;
    AVFrame *frame = av_frame_alloc();
    AVFrame *download = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    SwsContext *convert = nullptr;
};
}

std::unique_ptr<VideoDecoder> createDecoder() {
    auto decoder = std::make_unique<Decoder>();
    decoder->open();
    return decoder;
}
