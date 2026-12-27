#include "rdp_peer.h"
#include "keys.h"
#include "workspace.h"
#include <QLabel>
#include <QPushButton>
#include <QTest>

class WaylandTest : public QObject {
    Q_OBJECT
private slots:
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
