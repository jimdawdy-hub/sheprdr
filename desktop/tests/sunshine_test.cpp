#include "profile.h"
#include "video.h"
#include "sunshine.h"
#include <QProcess>
#include <QTest>

class SunshineTest : public QObject {
    Q_OBJECT
private slots:
    void streamProfile() {
        QByteArray toml = R"(
            [[tiles]]
            kind = "moonlight"
            id = "studio"
            label = "Studio"
            host = "studio.example"
            app = "Desktop"
            width = 1280
            height = 720
            fps = 30
            codec = "h264"
        )";
        auto tile = profiles(toml).first();
        QCOMPARE(tile.app, "Desktop");
        QCOMPARE(tile.fps, 30);
        QCOMPARE(tile.port, 47989);
        for (auto field : {"port=51389", "certificate_sha256='bad'", "username='alex'"})
            QVERIFY_EXCEPTION_THROWN(profiles(toml + field), QString);
        QVERIFY_EXCEPTION_THROWN(profiles(toml.replace("h264", "av1")), QString);
    }

    void independentPictures() {
        auto red = createDecoder(), blue = createDecoder();
        auto first = red->decode(sample("red"));
        auto second = blue->decode(sample("blue"));
        QCOMPARE(first.size(), QSize(160, 96));
        QCOMPARE(second.size(), first.size());
        QVERIFY(first.pixelColor(80, 48).red() > 240);
        QVERIFY(second.pixelColor(80, 48).blue() > 240);
        QVERIFY(blue->decode("invalid").isNull());
        QVERIFY(red->decode(sample("green")).pixelColor(80, 48).green() > 100);
        QVERIFY(first.pixelColor(80, 48).red() > 240);
    }

    void laptopResolutions() {
        auto decoder = createDecoder();
        for (auto size : {"1366x768", "1400x1050"}) {
            auto frame = decoder->decode(sample("red", size));
            QVERIFY(!frame.isNull());
            auto last = frame.pixelColor(frame.width() - 1, frame.height() - 1);
            QVERIFY(last.red() > 240 && last.green() < 20 && last.blue() < 20);
            QVERIFY(frame.bytesPerLine() >= 4 * frame.width());
        }
    }

    void serverReplies() {
        auto valid = QByteArray(R"(<root status_code="200"><uniqueid>abc</uniqueid>
            <PairStatus>1</PairStatus><appversion>7.1.431.-1</appversion>
            <HttpsPort>51384</HttpsPort><ServerCodecModeSupport>1</ServerCodecModeSupport>
            <state>SUNSHINE_SERVER_FREE</state><currentgame>0</currentgame></root>)");
        auto info = serverInfo(valid);
        QCOMPARE(info.id, "abc");
        QCOMPARE(info.port, 51384);
        QCOMPARE(info.action(7, "abc"), "launch");
        QVERIFY_EXCEPTION_THROWN(serverInfo(QByteArray(valid).replace("FREE", "UNKNOWN")).action(7, "abc"), QString);
        QVERIFY_EXCEPTION_THROWN(info.action(7, "other"), QString);
        auto busy = serverInfo(QByteArray(valid).replace("FREE", "BUSY").replace(">0<", ">8<"));
        QCOMPARE(busy.action(8, "abc"), "resume");
        QVERIFY_EXCEPTION_THROWN(busy.action(7, "abc"), QString);
        for (auto invalid : {QByteArray(valid).replace("200", "500"),
                             QByteArray(valid).replace("51384", "65536"),
                             QByteArray(valid).replace("7.1.431.-1", "invalid"),
                             QByteArray(valid).replace("abc</uniqueid>", "abc</uniqueid><uniqueid>a</uniqueid>"),
                             "<!DOCTYPE root>" + valid, valid + QByteArray(262145, ' ')})
            QVERIFY_EXCEPTION_THROWN(serverInfo(invalid), QString);
        auto apps = QByteArray(R"(<root status_code="200"><App><AppTitle>Desktop</AppTitle><ID>7</ID></App></root>)");
        QCOMPARE(applicationId(apps, "Desktop"), 7);
        QVERIFY_EXCEPTION_THROWN(applicationId(apps, "Missing"), QString);
        QVERIFY_EXCEPTION_THROWN(applicationId(apps.replace("</root>", "<App><AppTitle>B</AppTitle><ID>7</ID></App></root>"), "Desktop"), QString);
    }

    void bindsRtspToProfile() {
        QCOMPARE(streamUrl("rtspenc://other.example:51390", "guest.example"), "rtspenc://guest.example:51390");
        QCOMPARE(streamUrl("rtsp://other.example:51390", "::1"), "rtsp://[::1]:51390");
        for (auto url : {"rtsp://x", "http://x:80", "rtsp://user@x:1", "rtsp://x:0", "rtsp://x:55#url"})
            QVERIFY_EXCEPTION_THROWN(streamUrl(url, "guest.example"), QString);
    }

private:
    static QByteArray sample(const QString &color, const QString &size = "160x96") {
        QProcess process;
        process.start("ffmpeg", {"-loglevel", "error", "-f", "lavfi", "-i", "color=" + color + ":s=" + size,
                                 "-frames:v", "1", "-c:v", "libx264", "-tune", "zerolatency", "-f", "h264", "pipe:1"});
        if (!process.waitForFinished(5000) || process.exitCode()) qFatal("H.264 test fixture failed");
        return process.readAllStandardOutput();
    }
};
QTEST_GUILESS_MAIN(SunshineTest)
#include "sunshine_test.moc"
