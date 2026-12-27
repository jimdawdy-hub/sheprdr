#include "fakes.h"
#include "tile.h"
#include "stream_probe.h"
#include <QLabel>
#include <QPushButton>
#include <QRegularExpression>
#include <QTcpSocket>
#include <QTest>

class LiveTest : public QObject {
    Q_OBJECT
    QProcess server;
    Profile stream;

    bool listening() {
        QTcpSocket socket;
        socket.connectToHost(QHostAddress::LocalHost, stream.port);
        return socket.waitForConnected(100);
    }

private slots:
    void initTestCase() {
        QVERIFY(QFile::exists("/run/sheprdr-test") && !QFile::exists("/dev/uinput"));
        stream.host = "127.0.0.1";
        stream.port = 51389;
        stream.size = QSize(1280,720);
        stream.label = "Studio";
        stream.app = "Desktop";
        stream.fps = 30;
        QFile config("guest.conf");
        QVERIFY(config.open(QIODevice::WriteOnly));
        config.write("port = 51389\ncapture = x11\nencoder = software\nstream_audio = disabled\n"
                     "upnp = disabled\nsystem_tray = disabled\nmin_log_level = 3\nlog_path = /dev/null\n");
        config.close();
        auto env = QProcessEnvironment::systemEnvironment();
        env.insert("DISPLAY", ":72");
        server.setProcessEnvironment(env);
        server.setStandardOutputFile(QProcess::nullDevice());
        server.setStandardErrorFile(QProcess::nullDevice());
        server.start("sunshine", {"-0", config.fileName()});
        QVERIFY(server.waitForStarted());
        QTRY_VERIFY_WITH_TIMEOUT(listening(), 10000);
    }

    void wrongPin() {
        MemoryStore store;
        Tile tile(stream, store);
        tile.show();
        tile.activateWindow();
        auto action = tile.findChild<QPushButton *>("connection");
        auto message = tile.findChild<QLabel *>("message");
        action->click();
        QRegularExpression pin(R"(PIN (\d{4}))");
        QTRY_VERIFY(pin.match(message->text()).hasMatch());
        auto wrong = pin.match(message->text()).captured(1).toLatin1();
        wrong[0] = wrong[0] == '0' ? '1' : '0';
        server.write(wrong + "\n");
        QTRY_COMPARE(action->text(), "Reconnect");
        QVERIFY(message->text().contains("PIN"));
        QVERIFY(store.values.isEmpty());
    }

    void pairAndResume() {
        MemoryStore store;
        Tile tile(stream, store);
        tile.resize(700, 460);
        tile.show();
        tile.activateWindow();
        auto action = tile.findChild<QPushButton *>("connection");
        auto accept = tile.findChild<QPushButton *>("accept");
        auto message = tile.findChild<QLabel *>("message");
        auto screen = tile.findChild<QWidget *>("screen");
        action->click();
        QRegularExpression pin(R"(PIN (\d{4}))");
        QTRY_VERIFY_WITH_TIMEOUT(pin.match(message->text()).hasMatch(), 3000);
        server.write(pin.match(message->text()).captured(1).toLatin1() + "\n");
        QTRY_VERIFY(accept->isVisible());
        QVERIFY(message->text().contains("SHA-256"));
        QVERIFY(!screen->isVisible());
        accept->click();
        QTRY_VERIFY_WITH_TIMEOUT(screen->isVisible() || action->text() == "Reconnect", 15000);
        QVERIFY(screen->isVisible());
        auto image = screen->grab().toImage();
        auto pixel = image.pixelColor(image.width()/2, image.height()/3);
        QVERIFY(pixel.blue() > 150 && pixel.red() < 60);
        QTest::mouseClick(screen, Qt::LeftButton);
        QTRY_COMPARE(probe.clicks.load(), 1);
        QVERIFY(screen->hasFocus());
        QVERIFY(qAbs(probe.x.load()-640) < 4 && qAbs(probe.y.load()-360) < 4);
        for (auto type : {QEvent::KeyPress, QEvent::KeyRelease}) {
            QKeyEvent key(type, Qt::Key_A, {}, 38, 0, 0);
            QApplication::sendEvent(screen, &key);
        }
        QTRY_COMPARE(probe.releases.load(), 1);
        QCOMPARE(probe.presses.load(), 1);
        QCOMPARE(probe.lastKey.load(), 0x8041);
        QWheelEvent wheel(screen->rect().center(), {}, {}, QPoint(120, 0), {}, {}, Qt::NoScrollPhase, false);
        QApplication::sendEvent(screen, &wheel);
        QTRY_COMPARE_WITH_TIMEOUT(probe.scroll.load(), -120, 1000);
        action->click();
        QTRY_VERIFY(action->isEnabled());
        QVERIFY(!store.values.empty());
        action->click();
        QTRY_VERIFY_WITH_TIMEOUT(screen->isVisible() || action->text() == "Reconnect", 15000);
        QVERIFY(screen->isVisible());
        action->click();
        QTRY_VERIFY(action->isEnabled());
    }

    void cleanupTestCase() {
        server.terminate();
        if (!server.waitForFinished(3000)) {
            server.kill();
            server.waitForFinished();
        }
    }
};
QTEST_MAIN(LiveTest)
#include "live_test.moc"
