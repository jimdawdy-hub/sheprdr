#include "linux/capture.h"
#include "linux/camera_p.h"

#include <QTemporaryDir>
#include <QTest>
#include <chrono>
#include <thread>
#include <unistd.h>
extern "C" {
#include <libavcodec/avcodec.h>
}

using namespace std::chrono_literals;

namespace {

constexpr SheprdrCameraFormat low{640, 360, 15};

v4l2_pix_format yuyv()
{
    v4l2_pix_format source{};
    source.width = 320;
    source.height = 240;
    source.pixelformat = V4L2_PIX_FMT_YUYV;
    source.bytesperline = source.width * 2 + 32;
    return source;
}

QByteArray whiteFrame()
{
    const auto source = yuyv();
    QByteArray image(source.bytesperline * source.height, char(128));
    for (unsigned y = 0; y < source.height; ++y)
        for (unsigned x = 0; x < source.width; ++x)
            image[y * source.bytesperline + 2 * x] = char(220);
    return image;
}

struct Picture {
    QByteArray bytes;
    bool key;

    bool hasNal(int type) const
    {
        for (qsizetype i = 3; i < bytes.size(); ++i) {
            if (bytes[i - 3] == 0 && bytes[i - 2] == 0 && bytes[i - 1] == 1
                && (bytes[i] & 31) == type)
                return true;
        }
        return false;
    }
};

struct Codec {
    explicit Codec(const AVCodec *type = avcodec_find_decoder(AV_CODEC_ID_H264))
        : codec(avcodec_alloc_context3(type)) {}
    AVCodecContext *codec;
    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();

    ~Codec()
    {
        av_frame_free(&frame);
        av_packet_free(&packet);
        avcodec_free_context(&codec);
    }

    bool decode(const Picture &picture)
    {
        av_packet_unref(packet);
        if (av_new_packet(packet, picture.bytes.size()) < 0)
            return false;
        memcpy(packet->data, picture.bytes.constData(), packet->size);
        return avcodec_send_packet(codec, packet) == 0 && avcodec_receive_frame(codec, frame) == 0;
    }
};

} // namespace

class CameraTest : public QObject {
    Q_OBJECT
private slots:
    void discoversPhysicalCameraWithoutOpeningIt()
    {
        QTemporaryDir sysfs("camera-sys-XXXXXX");
        QVERIFY(sysfs.isValid());
        QDir sys(sysfs.path());
        QVERIFY(sys.mkpath("class/video4linux"));
        auto addNode = [&](QString parent, QString node, int index) {
            const QString path = sys.absoluteFilePath("devices/" + parent + "/video4linux/" + node);
            QVERIFY(sys.mkpath(path));
            QVERIFY(sys.mkpath(sys.absoluteFilePath("devices/" + parent + "/interface")));
            QVERIFY(QFile::link(sys.absoluteFilePath("devices/" + parent + "/interface"), path + "/device"));
            QFile name(path + "/name");
            QVERIFY(name.open(QIODevice::WriteOnly));
            name.write("Desk camera\n");
            QFile number(path + "/index");
            QVERIFY(number.open(QIODevice::WriteOnly));
            number.write(QByteArray::number(index));
            QVERIFY(QFile::link(path, sys.filePath("class/video4linux/" + node)));
        };
        addNode("usb1", "video1", 0);
        addNode("usb1", "video2", 1); // UVC metadata
        addNode("virtual", "video3", 0); // loopback
        const QString root = sys.filePath("class/video4linux");
        const auto nodes = camera::devices({}, root);
        QCOMPARE(nodes.size(), 1);
        QCOMPARE(nodes[0].path, "/dev/video1");
        QVERIFY(nodes[0].input.label.contains("Desk camera"));
        QVERIFY(!nodes[0].input.id.isEmpty());
        QVERIFY(sys.remove("class/video4linux/video1"));
        addNode("usb1", "video7", 0);
        const auto renamed = camera::devices({}, root);
        QCOMPARE(renamed.size(), 1);
        QCOMPARE(renamed[0].input.id, nodes[0].input.id);
        QFile serial(sys.filePath("devices/usb1/serial"));
        QVERIFY(serial.open(QIODevice::WriteOnly));
        serial.write("different-camera");
        serial.close();
        QVERIFY(camera::devices({}, root).first().input.id != nodes[0].input.id);
        std::stop_source stop;
        stop.request_stop();
        QVERIFY(camera::devices(stop.get_token(), root).isEmpty());
    }

    void missingSelectionAndCancellation()
    {
        QVERIFY(!recordCamera({}, {}, low, {}, {}).isEmpty());
        std::stop_source stop;
        stop.request_stop();
        QVERIFY(recordCamera(stop.get_token(), "missing", low, {}, {}).isEmpty());
        QVERIFY(cameras(stop.get_token()).isEmpty());
    }

    void cancelWithNoInput()
    {
        int pipefd[2];
        QVERIFY(pipe(pipefd) == 0);
        std::stop_source stop;
        const auto start = std::chrono::steady_clock::now();
        std::jthread cancel([&] {
            std::this_thread::sleep_for(10ms);
            stop.request_stop();
        });
        const bool readable = camera::waitForFrame(stop.get_token(), pipefd[0]);
        close(pipefd[0]);
        close(pipefd[1]);
        QVERIFY(!readable);
        QVERIFY(std::chrono::steady_clock::now() - start < 500ms);
    }

    void compressedCamera()
    {
        Codec jpeg(avcodec_find_encoder(AV_CODEC_ID_MJPEG));
        jpeg.codec->pix_fmt = AV_PIX_FMT_YUVJ420P;
        jpeg.codec->width = jpeg.frame->width = 320;
        jpeg.codec->height = jpeg.frame->height = 240;
        jpeg.codec->time_base = {1, 15};
        QVERIFY(avcodec_open2(jpeg.codec, nullptr, nullptr) == 0);
        jpeg.frame->format = jpeg.codec->pix_fmt;
        QVERIFY(av_frame_get_buffer(jpeg.frame, 0) == 0);
        for (int plane = 0; plane < 3; ++plane)
            memset(jpeg.frame->data[plane], plane ? 128 : 200, jpeg.frame->linesize[plane] * (plane ? 120 : 240));
        QVERIFY(avcodec_send_frame(jpeg.codec, jpeg.frame) == 0);
        QVERIFY(avcodec_receive_packet(jpeg.codec, jpeg.packet) == 0);

        Picture picture;
        camera::Encoder encoder({}, [] { return true; }, [&](auto bytes, size_t size, bool key) {
            picture = {QByteArray(reinterpret_cast<const char *>(bytes), size), key};
            return true;
        });
        auto source = yuyv();
        source.pixelformat = V4L2_PIX_FMT_MJPEG;
        source.bytesperline = 0;
        QVERIFY(encoder.open(source, low).isEmpty());
        const QByteArrayView compressed(reinterpret_cast<const char *>(jpeg.packet->data), jpeg.packet->size);
        QVERIFY(encoder.push(compressed, std::chrono::steady_clock::now()).isEmpty());
        Codec decoder;
        QVERIFY(avcodec_open2(decoder.codec, nullptr, nullptr) == 0);
        QVERIFY(decoder.decode(picture));
        // Full-range JPEG value 200 becomes 188 at video range (16 to 235).
        QVERIFY(qAbs(int(decoder.frame->data[0][320]) - 188) <= 3);
    }

    void negotiatedPictures_data()
    {
        QTest::addColumn<int>("width");
        QTest::addColumn<int>("height");
        QTest::addColumn<int>("fps");
        QTest::newRow("360p") << 640 << 360 << 15;
        QTest::newRow("720p") << 1280 << 720 << 30;
        QTest::newRow("1080p") << 1920 << 1080 << 30;
    }

    void negotiatedPictures()
    {
        QFETCH(int, width);
        QFETCH(int, height);
        QFETCH(int, fps);
        QList<Picture> output;
        camera::Encoder encoder({}, [] { return true; }, [&](auto bytes, size_t size, bool key) {
            output.append({QByteArray(reinterpret_cast<const char *>(bytes), size), key});
            return true;
        });
        QVERIFY(encoder.open(yuyv(), {unsigned(width), unsigned(height), unsigned(fps)}).isEmpty());
        const auto image = whiteFrame();
        const auto start = std::chrono::steady_clock::now();
        QVERIFY(encoder.push(image, start).isEmpty());
        QVERIFY(encoder.push(image, start + 1ms).isEmpty()); // too soon
        QVERIFY(encoder.push(image, start + 70ms).isEmpty());
        QVERIFY(encoder.push(image, start + 2s).isEmpty());
        QCOMPARE(output.size(), 3);

        Codec decoder;
        QVERIFY(avcodec_open2(decoder.codec, nullptr, nullptr) == 0);
        for (int i = 0; i < output.size(); ++i) {
            const Picture &picture = output[i];
            QCOMPARE(picture.key, i != 1);
            QCOMPARE(picture.hasNal(7) && picture.hasNal(8) && picture.hasNal(5), picture.key);
            QVERIFY(decoder.decode(picture));
            QCOMPARE(decoder.frame->width, width);
            QCOMPARE(decoder.frame->height, height);
#ifdef AV_PROFILE_H264_CONSTRAINED_BASELINE
            QCOMPARE(decoder.codec->profile, AV_PROFILE_H264_CONSTRAINED_BASELINE);
#else
            QCOMPARE(decoder.codec->profile, FF_PROFILE_H264_CONSTRAINED_BASELINE);
#endif
            QCOMPARE(decoder.codec->has_b_frames, 0);
            // The 4:3 image fills the height with black bars on each side.
            const auto *row = decoder.frame->data[0] + height / 2 * decoder.frame->linesize[0];
            QVERIFY(row[width / 8 - 8] < 30);
            QVERIFY(row[width / 8 + 8] > 200);
            QVERIFY(row[width - 8] < 30);
            QCOMPARE(avcodec_receive_frame(decoder.codec, decoder.frame), AVERROR(EAGAIN));
        }
    }

    void backpressureAndLoss()
    {
        QList<Picture> output;
        bool ready = false;
        std::stop_source stop;
        camera::Encoder encoder(stop.get_token(), [&] { return ready; }, [&](auto bytes, size_t size, bool key) {
            output.append({QByteArray(reinterpret_cast<const char *>(bytes), size), key});
            return output.size() != 2;
        });
        QVERIFY(encoder.open(yuyv(), low).isEmpty());
        const auto start = std::chrono::steady_clock::now();
        const auto image = whiteFrame();
        QVERIFY(encoder.push({}, start).isEmpty()); // skips processing entirely
        QVERIFY(output.isEmpty());
        ready = true;
        for (int i = 1; i <= 3; ++i)
            QVERIFY(encoder.push(image, start + 70ms * i).isEmpty());
        stop.request_stop();
        QVERIFY(encoder.push(image, start + 1s).isEmpty());
        QCOMPARE(output.size(), 3);
        QVERIFY(!output[1].key);
        const auto &restart = output[2];
        QVERIFY(restart.key && restart.hasNal(7) && restart.hasNal(8) && restart.hasNal(5));
        Codec fresh;
        QVERIFY(avcodec_open2(fresh.codec, nullptr, nullptr) == 0);
        QVERIFY(fresh.decode(restart));
    }
};

QTEST_APPLESS_MAIN(CameraTest)
#include "camera_test.moc"
