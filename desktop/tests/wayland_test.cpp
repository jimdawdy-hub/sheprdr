#include "rdp_peer.h"
#include "keys.h"
#include "workspace.h"
#include <QLabel>
#include <QClipboard>
#include <QBuffer>
#include <QProcess>
#include <QPushButton>
#include <QTest>

class WaylandTest : public QObject {
    Q_OBJECT
private slots:
    void returningToDesktop() {
        QVERIFY(QFile::exists("/run/sheprdr-test") && !QFile::exists("/dev/uinput"));
        QCOMPARE(QGuiApplication::platformName(), "wayland");
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.show();
        QTRY_VERIFY(tile.isActiveWindow());
        auto screen = tile.findChild<QWidget *>("screen");
        tile.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible());
        screen->setFocus();
        QTRY_VERIFY(screen->hasFocus());
        QTRY_VERIFY(peer.clipboard.load());
        QTest::qWait(150);

        // An independent client owns text. When it hides its window the
        // compositor delivers that selection again to the returning tile.
        QProcess owner;
        owner.start(QCoreApplication::applicationDirPath() + "/pattern", {"--external-selection"});
        QTRY_VERIFY(!screen->hasFocus());
        QTRY_VERIFY(owner.bytesAvailable());
        owner.closeWriteChannel();
        QTRY_VERIFY(screen->hasFocus());
        auto board = QApplication::clipboard();
        QTRY_VERIFY(!board->ownsClipboard() && !board->text().isEmpty());
        // Some compositors announce the same external selection again
        // after keyboard focus. No local copy happened in between.
        board->dataChanged();
        QTest::qWait(200);
        QCOMPARE(peer.offers.load(), 0);
        QTest::keyClick(screen, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
        QTRY_COMPARE(peer.transfers.load(), 1);
        auto button = tile.findChild<QPushButton *>("clipboard");
        QTRY_VERIFY(button->isEnabled());

        QImage image(3, 2, QImage::Format_RGB32);
        image.fill(Qt::green);
        {
            QMutexLocker lock(&peer.clipboardLock);
            peer.format = 8;
            QBuffer bmp(&peer.outgoing);
            QVERIFY(bmp.open(QIODevice::WriteOnly));
            QVERIFY(image.save(&bmp, "BMP"));
            peer.outgoing.remove(0, 14);
            peer.announce = true;
        }
        QTRY_VERIFY(board->image().convertToFormat(image.format()) == image);
        owner.terminate();
        QVERIFY(owner.waitForFinished());
        // An editor in another process needs an actual PNG offer on the wire.
        QProcess reader;
        reader.start(QCoreApplication::applicationDirPath() + "/pattern", {"--read-image"});
        QVERIFY(reader.waitForStarted());
        QTRY_COMPARE(reader.state(), QProcess::NotRunning);
        QCOMPARE(reader.exitStatus(), QProcess::NormalExit);
        QCOMPARE(reader.exitCode(), 0);
    }

    void shortcuts() {
        QVERIFY(QFile::exists("/run/sheprdr-test") && !QFile::exists("/dev/uinput"));
        QCOMPARE(QGuiApplication::platformName(), "wayland");
        RdpPeer peer;
        MemoryStore store;
        Profile p;
        p.host = "127.0.0.1";
        p.port = peer.serverPort();
        p.size = QSize(1280, 720);
        p.label = "Lab";
        p.pin = peer.identity.pin();
        Workspace window({p}, store);
        window.resize(900, 580);
        window.show();
        QTRY_VERIFY(window.isActiveWindow());
        auto action = window.findChild<QPushButton *>("connection");
        auto screen = window.findChild<QWidget *>("screen");
        auto keyboard = window.findChild<QLabel *>("keyboard");
        action->click();
        QTRY_VERIFY(screen->isVisible());
        QTest::mouseClick(screen, Qt::LeftButton);
        QVERIFY(screen->hasFocus());
        QVERIFY(keyboard);
        QTRY_VERIFY_WITH_TIMEOUT(keyboard->text().contains("Shortcuts remote"), 5000);
        QCOMPARE(shortcut({"key", "Super_L"}), 0);
        QTRY_COMPARE(peer.releases.load(), 1);
        QCOMPARE(peer.lastKey.load(), 0x15b);
        QCOMPARE(shortcut({"keydown", "Alt_L", "key", "Tab"}), 0);
        QTRY_COMPARE(peer.releases.load(), 2);
        QCOMPARE(peer.lastKey.load(), 0x0f);
        QCOMPARE(shortcut({"keyup", "Alt_L"}), 0);
        QTRY_COMPARE(peer.releases.load(), 3);
        QCOMPARE(peer.lastKey.load(), 0x38);
        QCOMPARE(shortcut({"key", "ctrl+shift+space"}), 0);
        QTRY_COMPARE(peer.releases.load(), 6);
        QCOMPARE(peer.keyUps[0x39].load(), 1);
        QVERIFY(screen->hasFocus());
        QCOMPARE(shortcut({"key", "ctrl+alt+shift+z"}), 0);
        QTRY_VERIFY(!screen->hasFocus());
        QTRY_COMPARE(peer.releases.load(), 9);
        QCOMPARE(peer.presses.load(), 9);
        QCOMPARE(peer.keyUps[0x2c].load(), 0);
        QVERIFY(keyboard->text().contains("Local"));
        if (QFile::exists("/run/sheprdr-test-keyboard")) {
            QVERIFY(!QFile::exists("/tmp/keyboard-local"));
            QCOMPARE(shortcut({"key", "alt+Tab"}), 0);
            QTRY_VERIFY(QFile::exists("/tmp/keyboard-local"));
        }
        QCOMPARE(shortcut({"key", "a"}), 0);
        QTest::qWait(100);
        QTest::mouseClick(screen, Qt::LeftButton);
        QTRY_VERIFY(keyboard->text().contains("Shortcuts remote"));
        QCOMPARE(shortcut({"key", "b"}), 0);
        QTRY_COMPARE(peer.lastKey.load(), 0x30);
        QTRY_COMPARE(peer.releases.load(), 10);
        QCOMPARE(peer.presses.load(), 10);
        QCOMPARE(shortcut({"key", "ctrl+alt+shift+Super_L+z"}), 0);
        QTRY_COMPARE(peer.releases.load(), 15);
        QCOMPARE(peer.presses.load(), 15);
        QVERIFY(screen->hasFocus());
        peer.drop = true;
        QTRY_VERIFY(!screen->isVisible());
        QVERIFY(keyboard->text().contains("Local"));
    }
};
QTEST_MAIN(WaylandTest)
#include "wayland_test.moc"
