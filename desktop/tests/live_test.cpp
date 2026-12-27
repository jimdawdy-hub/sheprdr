#include "fakes.h"
#include "workspace.h"
#include "rdp_peer.h"
#include "keys.h"
#include <QLineEdit>
#include "stream_probe.h"
#include "sunshine_http.h"
extern "C" {
#include <sheprdr_sunshine.h>
}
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

        // Keep the server pin but present an identity this server doesn't know.
        auto &entry = store.values.begin().value();
        auto saved = Pairing::decode(entry);
        SheprdrBytes bundle{}, cert{};
        QVERIFY(sheprdr_sunshine_identity(saved.password.constData(), &bundle, &cert));
        saved.bundle = QByteArray(reinterpret_cast<char *>(bundle.data), bundle.length);
        sheprdr_sunshine_bytes_free(&bundle);
        sheprdr_sunshine_bytes_free(&cert);
        entry = saved.encode();
        action->click();
        QTRY_VERIFY(accept->isVisible() || action->text() == "Reconnect");
        QVERIFY(accept->isVisible());
        QCOMPARE(accept->text(), "Pair again");
        action->click();
        QTRY_VERIFY(action->isEnabled());
        QVERIFY(store.values.cbegin().value() == saved.encode());
        action->click();
        QTRY_VERIFY(accept->isVisible());
        accept->click();
        QTRY_VERIFY(pin.match(message->text()).hasMatch());
        server.write(pin.match(message->text()).captured(1).toLatin1() + "\n");
        QTRY_VERIFY(accept->isVisible());
        QVERIFY(message->text().contains("SHA-256"));
        accept->click();
        QTRY_VERIFY_WITH_TIMEOUT(screen->isVisible(), 15000);
        action->click();
        QTRY_VERIFY(action->isEnabled());
        auto updated = Pairing::decode(store.values.cbegin().value());
        QVERIFY(updated.bundle != saved.bundle);
        QVERIFY(updated.certificate == saved.certificate);
        QCOMPARE(updated.serverId, saved.serverId);
    }

    void bothTiles() {
        MemoryStore store;
        RdpPeer peer;
        Profile rdp;
        rdp.label = "Lab";
        rdp.host = "127.0.0.1";
        rdp.port = peer.serverPort();
        rdp.size = QSize(1280, 720);
        rdp.pin = peer.identity.pin();
        rdp.username = "alex";
        Workspace window({rdp, stream}, store);
        window.show();
        window.activateWindow();
        auto screens = window.findChildren<QWidget *>("screen");
        auto connect = window.findChildren<QPushButton *>("connection");
        auto accept = window.findChildren<QPushButton *>("accept");
        auto messages = window.findChildren<QLabel *>("message");
        QCOMPARE(screens.size(), 2);
        auto left = screens.first(), right = screens.last();
        connect.last()->click();
        QRegularExpression pin(R"(PIN (\d{4}))");
        QTRY_VERIFY(pin.match(messages.last()->text()).hasMatch());
        server.write(pin.match(messages.last()->text()).captured(1).toLatin1() + "\n");
        QTRY_VERIFY(accept.last()->isVisible());
        accept.last()->click();
        QTRY_VERIFY_WITH_TIMEOUT(right->isVisible(), 15000);
        QTest::mouseClick(right, Qt::LeftButton);
        QVERIFY(right->hasFocus());
        connect.first()->click();
        auto secret = window.findChild<QLineEdit *>();
        QTRY_VERIFY(secret->isVisible());
        QVERIFY(right->hasFocus());
        secret->setText(QUuid::createUuid().toString());
        accept.first()->click();
        QTRY_VERIFY(left->isVisible());
        QVERIFY(right->hasFocus());
        auto presses = probe.presses.load(), releases = probe.releases.load();
        sendKey(37, true);
        QTRY_COMPARE(probe.presses.load(), presses + 1);
        QCOMPARE(probe.modifiers.load(), 2);
        QCOMPARE(peer.presses.load(), 0);
        QTest::mouseClick(left, Qt::LeftButton);
        QTRY_COMPARE(probe.releases.load(), releases + 1);
        QCOMPARE(probe.modifiers.load(), 0);
        QVERIFY(left->hasFocus());
        sendKey(37, true, true);
        sendKey(37, false);
        sendKey(38, true);
        QTRY_COMPARE(peer.presses.load(), 1);
        QCOMPARE(peer.lastKey.load(), 0x1e);
        QTest::mouseClick(right, Qt::LeftButton);
        QTRY_COMPARE(peer.releases.load(), 1);
        sendKey(38, true, true);
        sendKey(38, false);
        sendKey(56, true);
        QTRY_COMPARE(probe.presses.load(), presses + 2);
        QCOMPARE(probe.lastKey.load(), 0x8042);
        sendKey(56, false);
        QTRY_COMPARE(probe.releases.load(), releases + 2);
        QCOMPARE(peer.presses.load(), 1);
        QTest::mouseClick(left, Qt::LeftButton);
        sendKey(50, true);
        QTRY_COMPARE(peer.presses.load(), 2);
        peer.drop = true;
        QTRY_VERIFY(!left->isVisible());
        QTest::mouseClick(right, Qt::LeftButton);
        sendKey(50, false);
        sendKey(38, true);
        QTRY_COMPARE(probe.presses.load(), presses + 3);
        QCOMPARE(probe.modifiers.load(), 0);
        peer.drop = false;
        QTRY_COMPARE(connect.first()->text(), "Reconnect");
        connect.first()->click();
        QTRY_VERIFY(left->isVisible());
        connect.last()->click();
        QTRY_COMPARE(probe.releases.load(), releases + 3);
        QTRY_VERIFY(!right->isVisible());
        QTest::mouseClick(left, Qt::LeftButton);
        sendKey(38, true);
        sendKey(38, false);
        QTRY_COMPARE(peer.releases.load(), 2);
        QCOMPARE(peer.presses.load(), 3);
        auto frame = peer.frames.load();
        QTRY_VERIFY(peer.frames.load() >= frame + 5);
        QTRY_VERIFY(connect.last()->isEnabled());
        connect.last()->click();
        QTRY_VERIFY_WITH_TIMEOUT(right->isVisible(), 15000);
        QTest::mouseClick(right, Qt::LeftButton);
        sendKey(37, true);
        QTRY_COMPARE(probe.presses.load(), presses + 4);
        server.kill();
        server.waitForFinished();
        QTRY_VERIFY_WITH_TIMEOUT(!right->isVisible(), 20000);
        QTest::mouseClick(left, Qt::LeftButton);
        sendKey(37, true, true);
        sendKey(37, false);
        sendKey(56, true);
        sendKey(56, false);
        QTRY_COMPARE(peer.releases.load(), 3);
        QCOMPARE(peer.presses.load(), 4);
        QCOMPARE(peer.lastKey.load(), 0x30);
    }

    void cleanupTestCase() {
        if (server.state() == QProcess::NotRunning) return;
        server.terminate();
        if (!server.waitForFinished(3000)) {
            server.kill();
            server.waitForFinished();
        }
    }
};
QTEST_MAIN(LiveTest)
#include "live_test.moc"
