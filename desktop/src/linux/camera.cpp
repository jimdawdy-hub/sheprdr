#include "camera_p.h"

#include <QDir>
#include <QFile>
#include <QScopeGuard>
#include <QSize>
#include <cerrno>
#include <climits>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <utility>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswscale/swscale.h>
}

using namespace std::chrono_literals;

namespace {

const QString cameraDirectory = QStringLiteral("/sys/class/video4linux");

QString attribute(const QString &path)
{
    QFile file(path);
    return file.open(QFile::ReadOnly) ? QString::fromUtf8(file.readLine().trimmed()) : QString{};
}

bool supported(SheprdrCameraFormat format)
{
    return (format.width == 640 && format.height == 360 && format.fps == 15)
        || (format.width == 1280 && format.height == 720 && format.fps == 30)
        || (format.width == 1920 && format.height == 1080 && format.fps == 30);
}

bool jpeg(uint32_t format)
{
    return format == V4L2_PIX_FMT_MJPEG || format == V4L2_PIX_FMT_JPEG;
}

} // namespace

QList<camera::Device> camera::devices(std::stop_token stop, const QString &directory)
{
    QList<Device> result;
    if (stop.stop_requested())
        return result;
    const QDir root(directory);
    for (const QString &name : root.entryList({"video[0-9]*"}, QDir::Dirs)) {
        if (stop.stop_requested())
            break;
        const QString path = QFileInfo(root.filePath(name)).canonicalFilePath();
        // UVC exposes its metadata as an additional node. Never open devices to list them.
        if (path.isEmpty() || path.contains("/virtual/") || attribute(path + "/index") != "0")
            continue;
        const QString label = attribute(path + "/name");
        if (label.isEmpty())
            continue;
        // A new camera can inherit /dev/videoN. Bind to the physical port and camera instead.
        const QString id = QFileInfo(path).path() + "/" + label + "/" + attribute(path + "/device/../serial");
        result.append({{id, label + " (" + name + ")"}, "/dev/" + name});
    }
    return result;
}

QList<MediaInput> cameras(std::stop_token stop)
{
    QList<MediaInput> result;
    for (const auto &device : camera::devices(stop, cameraDirectory))
        result.append(device.input);
    return result;
}

camera::Encoder::Encoder(std::stop_token stop, std::function<bool()> ready, VideoSink submit)
    : stop(stop), ready(std::move(ready)), submit(std::move(submit))
{
}

camera::Encoder::~Encoder()
{
    sws_freeContext(scaler);
    av_packet_free(&packet);
    av_frame_free(&input);
    av_frame_free(&output);
    avcodec_free_context(&decoder);
    avcodec_free_context(&encoder);
}

QString camera::Encoder::open(v4l2_pix_format capture, SheprdrCameraFormat target)
{
    if (!supported(target))
        return "Unsupported camera output format.";
    source = capture;
    if (!source.width || !source.height || source.width > 4096 || source.height > 2160)
        return "Unsupported camera resolution.";

    packet = av_packet_alloc();
    input = av_frame_alloc();
    output = av_frame_alloc();
    if (!packet || !input || !output)
        return "Insufficient memory for camera capture.";
    if (jpeg(source.pixelformat)) {
        const AVCodec *codec = avcodec_find_decoder(AV_CODEC_ID_MJPEG);
        if (!codec || !(decoder = avcodec_alloc_context3(codec)))
            return "The camera needs an MJPEG decoder.";
        decoder->max_pixels = 4096 * 2160;
        if (avcodec_open2(decoder, codec, nullptr) < 0)
            return "Cannot start the MJPEG decoder.";
    } else {
        if (source.pixelformat != V4L2_PIX_FMT_YUYV || source.width % 2
            || source.bytesperline < 2 * source.width || source.bytesperline > INT_MAX)
            return "Unsupported camera pixel format.";
        input->format = AV_PIX_FMT_YUYV422;
        input->width = source.width;
        input->height = source.height;
        input->linesize[0] = source.bytesperline;
    }

    const AVCodec *codec = avcodec_find_encoder_by_name("libx264");
    if (!codec || !(encoder = avcodec_alloc_context3(codec)))
        return "Camera sharing needs FFmpeg with libx264.";
    encoder->width = output->width = target.width;
    encoder->height = output->height = target.height;
    encoder->pix_fmt = AV_PIX_FMT_YUV420P;
    encoder->framerate = {int(target.fps), 1};
    encoder->time_base = {1, int(target.fps)};
    encoder->gop_size = 2 * target.fps;
    encoder->max_b_frames = 0;
    encoder->thread_count = 2;
    encoder->bit_rate = target.width == 640 ? 1000000 : target.width == 1280 ? 3000000 : 6000000;
    encoder->log_level_offset = AV_LOG_INFO - AV_LOG_WARNING;
    if (av_opt_set(encoder->priv_data, "preset", "ultrafast", 0) < 0
        || av_opt_set(encoder->priv_data, "tune", "zerolatency", 0) < 0
        || av_opt_set(encoder->priv_data, "profile", "baseline", 0) < 0
        || av_opt_set(encoder->priv_data, "forced-idr", "1", 0) < 0
        || av_opt_set(encoder->priv_data, "x264-params", "annexb=1:repeat-headers=1", 0) < 0
        || avcodec_open2(encoder, codec, nullptr) < 0)
        return "Cannot start the H.264 camera encoder.";

    interval = std::chrono::duration_cast<Clock::duration>(1s) / target.fps;
    output->format = encoder->pix_fmt;
    output->pts = 0;
    if (av_frame_get_buffer(output, 0) < 0)
        return "Cannot allocate the camera picture.";
    const ptrdiff_t strides[] = {output->linesize[0], output->linesize[1], output->linesize[2], 0};
    if (av_image_fill_black(output->data, strides, encoder->pix_fmt, AVCOL_RANGE_MPEG,
                            output->width, output->height) < 0)
        return "Cannot initialize the camera picture.";
    return {};
}

QString camera::Encoder::push(QByteArrayView bytes, Clock::time_point now)
{
    if (stop.stop_requested() || now + 1ms < nextFrame || !ready())
        return {};
    nextFrame = (now - nextFrame >= interval ? now : nextFrame) + interval;

    if (decoder) {
        // FFmpeg requires readable zero padding after compressed input.
        av_packet_unref(packet);
        if (bytes.empty() || bytes.size() > INT_MAX || av_new_packet(packet, bytes.size()) < 0)
            return "Invalid MJPEG camera frame.";
        memcpy(packet->data, bytes.data(), bytes.size());
        if (avcodec_send_packet(decoder, packet) < 0 || avcodec_receive_frame(decoder, input) < 0
            || input->width != int(source.width) || input->height != int(source.height))
            return "Cannot decode the camera picture.";
    } else {
        if (size_t(bytes.size()) < size_t(source.bytesperline) * (source.height - 1) + 2 * source.width)
            return "Incomplete camera picture.";
        input->data[0] = reinterpret_cast<uint8_t *>(const_cast<char *>(bytes.data()));
    }

    const QSize fit = QSize(input->width, input->height).scaled(output->width, output->height, Qt::KeepAspectRatio);
    const int w = fit.width() & ~1, h = fit.height() & ~1;
    const int x = ((output->width - w) / 2) & ~1, y = ((output->height - h) / 2) & ~1;
    // Use explicit color range instead of FFmpeg's deprecated full-range JPEG formats.
    auto format = AVPixelFormat(input->format);
    switch (format) {
    case AV_PIX_FMT_YUVJ420P: format = AV_PIX_FMT_YUV420P; break;
    case AV_PIX_FMT_YUVJ422P: format = AV_PIX_FMT_YUV422P; break;
    case AV_PIX_FMT_YUVJ444P: format = AV_PIX_FMT_YUV444P; break;
    case AV_PIX_FMT_YUVJ440P: format = AV_PIX_FMT_YUV440P; break;
    default: break;
    }
    scaler = sws_getCachedContext(scaler, input->width, input->height, format,
                                  w, h, encoder->pix_fmt, SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
    if (!scaler || av_frame_make_writable(output) < 0)
        return "Cannot prepare the camera picture.";
    if (input->color_range == AVCOL_RANGE_JPEG || format != input->format) {
        const int *matrix = sws_getCoefficients(SWS_CS_DEFAULT);
        if (sws_setColorspaceDetails(scaler, matrix, 1, matrix, 0, 0, 1 << 16, 1 << 16) < 0)
            return "Cannot convert camera colors.";
    }
    uint8_t *planes[4]{};
    for (int i = 0; i < 3; ++i) {
        const int shift = i == 0 ? 0 : 1; // 4:2:0 chroma planes have half the width and height.
        planes[i] = output->data[i] + (y >> shift) * output->linesize[i] + (x >> shift);
    }
    if (sws_scale(scaler, input->data, input->linesize, 0, input->height, planes, output->linesize) != h)
        return "Cannot resize the camera picture.";

    output->pict_type = forceKey || now >= nextKey ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    if (avcodec_send_frame(encoder, output) < 0 || avcodec_receive_packet(encoder, packet) < 0)
        return "Cannot encode the camera picture.";
    ++output->pts;
    const bool key = packet->flags & AV_PKT_FLAG_KEY;
    if (key)
        nextKey = now + 2s;
    if (!stop.stop_requested())
        forceKey = !submit(packet->data, packet->size, key);
    return {};
}

bool camera::waitForFrame(std::stop_token stop, int fd)
{
    const auto deadline = Encoder::Clock::now() + 3s;
    pollfd item{fd, POLLIN, 0};
    while (!stop.stop_requested() && Encoder::Clock::now() < deadline) {
        const int n = poll(&item, 1, 40);
        if (n > 0)
            return (item.revents & POLLIN) && !stop.stop_requested();
        if (n < 0 && errno != EINTR)
            break;
    }
    return false;
}

namespace {

QString selectedCamera(std::stop_token stop, const QString &id)
{
    for (const auto &device : camera::devices(stop, cameraDirectory)) {
        if (device.input.id == id)
            return device.path;
    }
    return {};
}

struct Mapping {
    Q_DISABLE_COPY_MOVE(Mapping)
    Mapping() = default;
    void *data = MAP_FAILED;
    size_t size = 0;
    ~Mapping()
    {
        if (data != MAP_FAILED)
            munmap(data, size);
    }
};

QString stream(std::stop_token stop, const QString &id, SheprdrCameraFormat target, camera::Encoder &encoder)
{
    const QString path = selectedCamera(stop, id);
    if (path.isEmpty() || stop.stop_requested())
        return "The selected camera is disconnected.";
    const int fd = open(QFile::encodeName(path).constData(), O_RDWR | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
    if (fd < 0)
        return "Cannot open the selected camera. Check camera access and other apps.";
    const auto closeDevice = qScopeGuard([fd] { close(fd); });
    // Recheck after opening in case the device number was reused during selection.
    if (selectedCamera(stop, id) != path)
        return "The selected camera changed. Select it again.";

    v4l2_capability caps{};
    if (ioctl(fd, VIDIOC_QUERYCAP, &caps) < 0)
        return "Cannot query the selected camera.";
    const auto flags = caps.capabilities & V4L2_CAP_DEVICE_CAPS ? caps.device_caps : caps.capabilities;
    if (!(flags & V4L2_CAP_VIDEO_CAPTURE) || !(flags & V4L2_CAP_STREAMING)
        || (flags & V4L2_CAP_VIDEO_OUTPUT))
        return "This device does not support camera capture.";

    v4l2_format format{};
    format.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    auto &pixels = format.fmt.pix;
    // Prefer compressed capture so HD fits over USB 2.0. Drivers may adjust size and format.
    for (auto type : {V4L2_PIX_FMT_MJPEG, V4L2_PIX_FMT_YUYV}) {
        pixels = {};
        pixels.width = target.width;
        pixels.height = target.height;
        pixels.pixelformat = type;
        pixels.field = V4L2_FIELD_ANY;
        if (ioctl(fd, VIDIOC_S_FMT, &format) == 0
            && (jpeg(pixels.pixelformat) || pixels.pixelformat == V4L2_PIX_FMT_YUYV))
            break;
        if (type == V4L2_PIX_FMT_YUYV)
            return "The camera must support MJPEG or YUYV video.";
    }
    v4l2_streamparm rate{};
    rate.type = format.type;
    rate.parm.capture.timeperframe = {1, target.fps};
    ioctl(fd, VIDIOC_S_PARM, &rate); // Optional. The encoder also limits frame rate.
    if (auto error = encoder.open(pixels, target); !error.isEmpty())
        return error;

    v4l2_requestbuffers request{};
    request.type = format.type;
    request.memory = V4L2_MEMORY_MMAP;
    request.count = 4;
    if (ioctl(fd, VIDIOC_REQBUFS, &request) < 0 || !request.count)
        return "Cannot allocate camera buffers. Close other camera apps.";
    std::vector<Mapping> buffers(request.count);
    for (unsigned i = 0; i < request.count; ++i) {
        if (stop.stop_requested())
            return {};
        v4l2_buffer buffer{};
        buffer.type = request.type;
        buffer.memory = request.memory;
        buffer.index = i;
        if (ioctl(fd, VIDIOC_QUERYBUF, &buffer) < 0)
            return "Cannot query a camera buffer.";
        auto &mapping = buffers[i];
        mapping.size = buffer.length;
        mapping.data = mmap(nullptr, buffer.length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, buffer.m.offset);
        if (mapping.data == MAP_FAILED || ioctl(fd, VIDIOC_QBUF, &buffer) < 0)
            return "Cannot prepare camera buffers.";
    }
    if (stop.stop_requested())
        return {};
    if (ioctl(fd, VIDIOC_STREAMON, &request.type) < 0)
        return "Cannot start the camera. Check USB bandwidth or close other camera apps.";
    const auto stopStream = qScopeGuard([&] { ioctl(fd, VIDIOC_STREAMOFF, &request.type); });

    while (camera::waitForFrame(stop, fd)) {
        v4l2_buffer buffer{};
        buffer.type = request.type;
        buffer.memory = request.memory;
        if (ioctl(fd, VIDIOC_DQBUF, &buffer) < 0) {
            if (errno == EAGAIN || errno == EINTR)
                continue;
            return "Cannot read the selected camera.";
        }
        if (buffer.index >= buffers.size() || buffer.bytesused > buffers[buffer.index].size)
            return "Invalid camera buffer.";
        if (!(buffer.flags & V4L2_BUF_FLAG_ERROR) && buffer.bytesused) {
            const auto *data = static_cast<const char *>(buffers[buffer.index].data);
            const auto error = encoder.push({data, buffer.bytesused}, camera::Encoder::Clock::now());
            if (!error.isEmpty())
                return error;
        }
        if (ioctl(fd, VIDIOC_QBUF, &buffer) < 0)
            return "The camera stopped providing pictures.";
    }
    return "The camera stopped responding or was disconnected.";
}

} // namespace

QString recordCamera(std::stop_token stop, const QString &id, SheprdrCameraFormat format,
                     std::function<bool()> ready, VideoSink submit)
{
    if (stop.stop_requested())
        return {};
    if (id.isEmpty())
        return "Select a camera to share.";
    if (!supported(format) || !ready || !submit)
        return "Invalid camera settings.";
    camera::Encoder encoder(stop, std::move(ready), std::move(submit));
    const auto error = stream(stop, id, format, encoder);
    return stop.stop_requested() ? QString{} : error;
}
