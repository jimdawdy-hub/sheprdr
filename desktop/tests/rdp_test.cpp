#include "rdp_peer.h"
#include "workspace.h"
#include "keys.h"
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QTest>
#include <QSignalSpy>

class RdpTest : public QObject {
    Q_OBJECT
private slots:
    void declineBeforeSignIn() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = "127.0.0.1";
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        Tile tile(p, store);
        tile.resize(380, 360);
        tile.show();
        auto action = tile.findChild<QPushButton *>("connection");
        auto message = tile.findChild<QLabel *>("message");
        action->click();
        QTRY_VERIFY(tile.findChild<QPushButton *>("accept")->isVisible());
        auto lines = message->text().split('\n');
        for (const auto &line : lines.mid(1))
            QVERIFY(message->fontMetrics().horizontalAdvance(line) <= message->width());
        action->click();
        QTRY_VERIFY(action->isEnabled());
        QVERIFY(store.values.empty());
        QCOMPARE(peer.frames.load(), 0);
    }

    void replaceSavedPassword() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = "127.0.0.1";
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        p.username = "alex";
        Tile tile(p, store);
        tile.show();
        auto action = tile.findChild<QPushButton *>("connection");
        auto accept = tile.findChild<QPushButton *>("accept");
        auto field = tile.findChild<QLineEdit *>();
        auto screen = tile.findChild<QWidget *>("screen");
        auto edit = tile.findChild<QPushButton *>("newPassword");
        QVERIFY(edit);
        for (int i = 0; i < 2; ++i) {
            (i == 0 ? action : edit)->click();
            QTRY_VERIFY(field->isVisible());
            auto value = QUuid::createUuid().toString();
            field->setText(value);
            accept->click();
            QTRY_VERIFY(screen->isVisible());
            action->click();
            QTRY_VERIFY(action->isEnabled());
            QVERIFY(store.values.values().contains(value.toUtf8()));
        }
    }

    void newCertificateNeedsFreshLogin() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = "127.0.0.1";
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.username = "alex";
        for (int attempt = 0; attempt < 2; ++attempt) {
            p.pin = peer.identity.pin();
            Tile tile(p, store);
            tile.show();
            auto field = tile.findChild<QLineEdit *>();
            auto screen = tile.findChild<QWidget *>("screen");
            auto action = tile.findChild<QPushButton *>("connection");
            action->click();
            QTRY_VERIFY(field->isVisible() || screen->isVisible());
            QVERIFY(field->isVisible());
            field->setText(QUuid::createUuid().toString());
            tile.findChild<QPushButton *>("accept")->click();
            QTRY_VERIFY(screen->isVisible());
            action->click();
            QTRY_VERIFY(action->isEnabled());
            peer.identity = TestIdentity();
        }
    }

    void reconnectSettings() {
        auto tiles = profiles(R"(
            [window]
            auto_reconnect = false
            [[tiles]]
            id = "primary"
            label = "Primary"
            kind = "rdp"
            host = "lab.example"
            port = 3389
            width = 800
            height = 600
            [[tiles]]
            id = "secondary"
            label = "Secondary"
            kind = "moonlight"
            host = "lab.example"
            app = "Desktop"
            codec = "h264"
            width = 800
            height = 600
            fps = 30
            auto_reconnect = true
        )");
        MemoryStore store;
        Tile first(tiles.first(), store), second(tiles.last(), store);
        QVERIFY(!first.property("autoReconnect").toBool());
        QVERIFY(second.property("autoReconnect").toBool());
    }

    void wakeAfterSleep() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.show();
        auto screen = tile.findChild<QWidget *>("screen");
        auto button = tile.findChild<QPushButton *>("connection");
        button->click();
        QTRY_VERIFY(screen->isVisible());
        QSignalSpy connections(&peer, &QTcpServer::newConnection);
        QVERIFY(QMetaObject::invokeMethod(&tile, "prepareForSleep", Q_ARG(bool, true)));
        QTRY_VERIFY(!screen->isVisible());
        QTest::qWait(250);
        QCOMPARE(connections.size(), 0);
        QVERIFY(QMetaObject::invokeMethod(&tile, "prepareForSleep", Q_ARG(bool, false)));
        QTRY_VERIFY_WITH_TIMEOUT(screen->isVisible(), 6000);
        QVERIFY(connections.size() >= 2); // Service check, then RDP.
        button->click();
        QTRY_VERIFY(button->isEnabled());
        connections.clear();
        QVERIFY(QMetaObject::invokeMethod(&tile, "networkChanged"));
        QTest::qWait(550);
        QCOMPARE(connections.size(), 0);
    }

    void changedCertificateStopsRetry() { rejectAutomaticSignIn(true); }
    void forgottenPasswordStopsRetry() { rejectAutomaticSignIn(false); }

    void endSession_data() {
        QTest::addColumn<uint>("reason");
        QTest::newRow("takeover") << 0x05u; // ERRINFO_DISCONNECTED_BY_OTHER_CONNECTION
        QTest::newRow("logout") << 0x0cu;   // ERRINFO_LOGOFF_BY_USER
    }

    void endSession() {
        QFETCH(uint, reason);
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.show();
        auto button = tile.findChild<QPushButton *>("connection");
        button->click();
        QTRY_VERIFY(tile.findChild<QWidget *>("screen")->isVisible());
        QSignalSpy connections(&peer, &QTcpServer::newConnection);
        peer.reason = reason;
        QTRY_COMPARE(button->text(), "Reconnect");
        QVERIFY(!tile.findChild<QPushButton *>("cancelRetry")->isVisible());
        QVERIFY(QMetaObject::invokeMethod(&tile, "networkChanged"));
        QTest::qWait(2200);
        QCOMPARE(connections.size(), 0);
    }

    void routeSwitch() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.show();
        auto screen = tile.findChild<QWidget *>("screen");
        tile.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible());
        QSignalSpy connections(&peer, &QTcpServer::newConnection);
        for (int i = 0; i < 3; ++i)
            QVERIFY(QMetaObject::invokeMethod(&tile, "networkChanged"));
        QTRY_VERIFY(!screen->isVisible());
        QTRY_VERIFY(screen->isVisible());
        QCOMPARE(connections.size(), 2);
    }

    void recoverFromDrop() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.show();
        auto button = tile.findChild<QPushButton *>("connection");
        auto screen = tile.findChild<QWidget *>("screen");
        button->click();
        QTRY_VERIFY(screen->isVisible());
        peer.drop = true;
        QTRY_COMPARE(button->text(), "Reconnect");
        peer.drop = false;
        auto cancel = tile.findChild<QPushButton *>("cancelRetry");
        QVERIFY(cancel && cancel->isVisible());
        QTRY_VERIFY_WITH_TIMEOUT(screen->isVisible(), 6000);
        QVERIFY(!cancel->isVisible());
        peer.drop = true;
        QTRY_VERIFY(cancel->isVisible());
        peer.drop = false;
        cancel->click();
        QTest::qWait(2300);
        QVERIFY(!cancel->isVisible() && !screen->isVisible());
        QCOMPARE(button->text(), "Reconnect");
    }

private:
    void rejectAutomaticSignIn(bool changeCertificate) {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        if (!changeCertificate) p.username = "guest";
        Tile tile(p, store);
        tile.show();
        auto screen = tile.findChild<QWidget *>("screen");
        auto accept = tile.findChild<QPushButton *>("accept");
        auto message = tile.findChild<QLabel *>("message");
        tile.findChild<QPushButton *>("connection")->click();
        if (!changeCertificate) {
            QTRY_VERIFY(accept->isVisible());
            tile.findChild<QLineEdit *>()->setText(QUuid::createUuid().toString());
            accept->click();
        }
        QTRY_VERIFY(screen->isVisible());
        if (changeCertificate) peer.identity = TestIdentity();
        else store.values.clear();
        QVERIFY(QMetaObject::invokeMethod(&tile, "networkChanged"));
        QTRY_VERIFY(message->text().contains(changeCertificate ? "certificate changed" : "sign-in required"));
        QVERIFY(!accept->isVisible());
        QVERIFY(!tile.findChild<QPushButton *>("cancelRetry")->isVisible());
    }

private slots:
    void heldKeys() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = "127.0.0.1";
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.resize(480, 360);
        tile.show();
        tile.activateWindow();
        auto action = tile.findChild<QPushButton *>("connection");
        auto screen = tile.findChild<QWidget *>("screen");
        action->click();
        QTRY_VERIFY(screen->isVisible());
        QTest::mouseClick(screen, Qt::LeftButton);
        sendKey(37, true);
        QTRY_COMPARE(peer.presses.load(), 1);
        action->setFocus();
        QTRY_COMPARE(peer.releases.load(), 1);
        QTest::mouseClick(screen, Qt::LeftButton);
        sendKey(37, true, true);
        sendKey(37, false);
        sendKey(38, true);
        QTRY_VERIFY(peer.lastKey.load() == 0x1e);
        QCOMPARE(peer.presses.load(), 2);
        action->click();
        QTRY_VERIFY(action->isEnabled());
        QTRY_COMPARE_WITH_TIMEOUT(peer.releases.load(), 2, 500);
    }

    void bothKinds() {
        MemoryStore store;
        Profile a, b;
        a.label = "First";
        b.app = "Desktop";
        b.label = "Second";
        Workspace window({a,a,b}, store);
        QCOMPARE(window.findChildren<QWidget *>("screen").size(), 2);
        auto titles = window.findChildren<QLabel *>("title");
        QCOMPARE(titles.size(), 2);
        QCOMPARE(titles.last()->text(), "Second");
    }

    void localEscape_data() {
        QTest::addColumn<int>("key");
        QTest::addColumn<int>("scan");
        QTest::newRow("US") << int(Qt::Key_Z) << 52;
        QTest::newRow("German Z") << int(Qt::Key_Z) << 29;
        QTest::newRow("Cyrillic Ya") << int(U'Я') << 52;
    }

    void localEscape() {
        QFETCH(int, key);
        QFETCH(int, scan);
        MemoryStore store;
        RdpPeer peer;
        Profile profile;
        profile.host = "127.0.0.1";
        profile.port = peer.serverPort();
        profile.size = QSize(1280, 720);
        profile.pin = peer.identity.pin();
        Workspace window({profile}, store);
        window.show();
        window.activateWindow();
        window.findChild<QPushButton *>("connection")->click();
        auto screen = window.findChild<QWidget *>("screen");
        QTRY_VERIFY(screen->isVisible());
        QTest::mousePress(screen, Qt::LeftButton);
        QVERIFY(screen->hasFocus());
        sendKey(37, true);
        sendKey(64, true);
        sendKey(50, true);
        QTRY_COMPARE(peer.presses.load(), 3);
        QKeyEvent escape(QEvent::KeyPress, key, Qt::ControlModifier | Qt::AltModifier | Qt::ShiftModifier,
                         scan, 0, 0);
        QApplication::sendEvent(screen, &escape);
        QVERIFY(!screen->hasFocus());
        QTRY_COMPARE(peer.releases.load(), 3);
        QCOMPARE(peer.presses.load(), 3);
        QCOMPARE(peer.keyUps[0x1d].load(), 1); // Ctrl
        QCOMPARE(peer.keyUps[0x38].load(), 1); // Alt
        QCOMPARE(peer.keyUps[0x2a].load(), 1); // Shift
        QTRY_COMPARE(peer.buttonUps.load(), 1);
        QTest::mouseRelease(screen, Qt::LeftButton);
        sendKey(scan, false);
        sendKey(37, false);
        sendKey(64, false);
        sendKey(50, false);
        sendKey(38, true);
        sendKey(38, false);
        auto keyboard = window.findChild<QLabel *>("keyboard");
        QVERIFY(keyboard && keyboard->text().contains("Local"));
        QTest::mouseClick(screen, Qt::LeftButton);
        QVERIFY(keyboard->text().contains("Ctrl+Alt+Shift+Z"));
        sendKey(56, true);
        sendKey(56, false);
        QTRY_COMPARE(peer.lastKey.load(), 0x30);
        QCOMPARE(peer.presses.load(), 4);
        QCOMPARE(peer.releases.load(), 4);
        QCOMPARE(peer.buttonUps.load(), 2);
    }

    void otherShortcutsStayRemote() {
        MemoryStore store;
        RdpPeer peer;
        Profile profile;
        profile.host = "127.0.0.1";
        profile.port = peer.serverPort();
        profile.size = QSize(800, 600);
        profile.pin = peer.identity.pin();
        Workspace window({profile}, store);
        window.show();
        window.activateWindow();
        window.findChild<QPushButton *>("connection")->click();
        auto screen = window.findChild<QWidget *>("screen");
        QTRY_VERIFY(screen->isVisible());
        QTest::mouseClick(screen, Qt::LeftButton);
        const auto ctrl = Qt::ControlModifier, alt = Qt::AltModifier, shift = Qt::ShiftModifier;
        struct Shortcut {
            int key, scan;
            Qt::KeyboardModifiers modifiers;
            int rdpCode;
        };
        const Shortcut shortcuts[] = {
            {Qt::Key_Space, 65, ctrl | shift, 0x39},
            {Qt::Key_Z, 52, ctrl | shift, 0x2c},
            {Qt::Key_Z, 52, ctrl | alt, 0x2c},
            {Qt::Key_Z, 52, alt | shift, 0x2c},
            {Qt::Key_Z, 52, ctrl | alt | shift | Qt::MetaModifier, 0x2c},
            {Qt::Key_Y, 52, ctrl | alt | shift, 0x2c}, // German Y
        };
        int expected = 0;
        for (const auto &[key, scan, mods, rdpCode] : shortcuts) {
            for (auto type : {QEvent::KeyPress, QEvent::KeyRelease}) {
                QKeyEvent event(type, key, mods, scan, 0, 0);
                QApplication::sendEvent(screen, &event);
            }
            QVERIFY(screen->hasFocus());
            ++expected;
            QTRY_COMPARE(peer.releases.load(), expected);
            QCOMPARE(peer.lastKey.load(), rdpCode);
        }
    }

    void leaveWindow() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = "127.0.0.1";
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Workspace window({p}, store);
        window.show();
        window.activateWindow();
        window.findChild<QPushButton *>("connection")->click();
        auto screen = window.findChild<QWidget *>("screen");
        QTRY_VERIFY(screen->isVisible());
        QTest::mousePress(screen, Qt::LeftButton);
        sendKey(64, true);
        QTRY_COMPARE(peer.presses.load(), 1);
        QWidget other;
        other.show();
        other.activateWindow();
        QTRY_VERIFY(other.isActiveWindow());
        QTRY_COMPARE(peer.releases.load(), 1);
        QTRY_COMPARE(peer.buttonUps.load(), 1);
        QVERIFY(window.findChild<QLabel *>("keyboard")->text().contains("Local"));
    }

    void focusAfterDrop() {
        MemoryStore store;
        RdpPeer peer;
        Profile first, second;
        first.host = "127.0.0.1";
        first.port = peer.serverPort();
        first.size = QSize(800, 600);
        first.username = "alex";
        first.label = "Lab";
        second.label = "Studio";
        second.app = "Desktop";
        Workspace window({first, second}, store);
        window.show();
        window.activateWindow();
        auto buttons = window.findChildren<QPushButton *>("connection");
        auto accept = window.findChild<QPushButton *>("accept");
        auto field = window.findChild<QLineEdit *>();
        auto screen = window.findChild<QWidget *>("screen");
        auto click = [&](QWidget *target) {
            QTest::mouseClick(window.windowHandle(), Qt::LeftButton, {},
                              target->mapTo(&window, target->rect().center()));
        };
        QTRY_VERIFY(window.isActiveWindow());
        click(buttons.first());
        QTRY_VERIFY(accept->isVisible());
        click(accept);
        QTRY_VERIFY(field->isVisible());
        QVERIFY(field->hasFocus());
        field->setText(QUuid::createUuid().toString());
        click(accept);
        QTRY_VERIFY(screen->isVisible());
        auto titles = window.findChildren<QLabel *>("title");
        auto notice = window.findChildren<QLabel *>("message").last();
        for (auto label : {titles.first(), titles.last(), notice}) {
            click(screen);
            QVERIFY(screen->hasFocus());
            click(label);
            QVERIFY(!screen->hasFocus());
            sendKey(38, true);
            sendKey(38, false);
        }
        for (auto position : {QPoint(1, 1), screen->mapTo(&window, QPoint(2, 2))}) {
            click(screen);
            QVERIFY(screen->hasFocus());
            QTest::mouseClick(window.windowHandle(), Qt::LeftButton, {}, position);
            QVERIFY(!screen->hasFocus());
        }
        click(screen);
        sendKey(56, true);
        QTRY_COMPARE(peer.lastKey.load(), 0x30);
        QCOMPARE(peer.presses.load(), 1);
        peer.drop = true;
        QTRY_VERIFY(!screen->isVisible());
        QVERIFY(!buttons.last()->hasFocus());
        QSignalSpy other(buttons.last(), &QPushButton::clicked);
        QTest::keyClick(window.windowHandle(), Qt::Key_Space);
        QCOMPARE(other.count(), 0);
        peer.drop = false;
        QTRY_VERIFY(buttons.first()->isEnabled());
        click(buttons.first());
        QTRY_VERIFY(screen->isVisible());
        buttons.first()->setFocus();
        QTest::keyClick(window.windowHandle(), Qt::Key_Space);
        QTRY_VERIFY(!screen->isVisible());
        QTest::keyClick(window.windowHandle(), Qt::Key_Space);
        QCOMPARE(other.count(), 0);
    }

    void liveTile() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = "127.0.0.1";
        p.port = peer.serverPort();
        p.label = "Example";
        p.size = QSize(800, 600);
        p.username = "alex";
        Tile tile(p, store);
        tile.resize(560, 420);
        tile.show();
        tile.activateWindow();
        auto action = tile.findChild<QPushButton *>("connection");
        auto accept = tile.findChild<QPushButton *>("accept");
        auto prompt = tile.findChild<QLabel *>("message");
        auto secret = tile.findChild<QLineEdit *>();
        auto screen = tile.findChild<QWidget *>("screen");
        QVERIFY(action && accept && prompt && secret && screen);
        action->click();
        QTRY_VERIFY(prompt->text().remove(':').remove('\n').toLower().contains(peer.identity.pin()));
        QCOMPARE(peer.frames.load(), 0);
        accept->click();
        QTRY_VERIFY(secret->isVisible());
        QCOMPARE(secret->echoMode(), QLineEdit::Password);
        secret->setText(QUuid::createUuid().toString());
        accept->click();
        QTRY_VERIFY(screen->isVisible());
        QTRY_VERIFY(peer.frames.load() > 1);
        QTRY_VERIFY_WITH_TIMEOUT(tile.presentedFrames() > 1, 500);
        QCOMPARE(tile.findChild<QLabel *>("state")->text(), "RDP · Software");
        auto image = screen->grab().toImage();
        auto content = QSize(800,600).scaled(image.size(), Qt::KeepAspectRatio);
        auto pixel = image.pixelColor((image.width()-content.width())/2+8,
                                      (image.height()-content.height())/2+8);
        QCOMPARE(pixel.red(), 32);
        QCOMPARE(pixel.green(), 96);
        QTest::mouseClick(screen, Qt::LeftButton, {}, screen->rect().center());
        QTRY_COMPARE(peer.clicks.load(), 1);
        QVERIFY(qAbs(peer.x.load() - 400) < 4 && qAbs(peer.y.load() - 300) < 4);
        QVERIFY(screen->hasFocus());
        for (auto type : {QEvent::KeyPress, QEvent::KeyRelease}) {
            QKeyEvent event(type, Qt::Key_A, {}, 38, 0, 0x12);
            QApplication::sendEvent(screen, &event);
        }
        QTRY_COMPARE(peer.releases.load(), 1);
        QCOMPARE(peer.presses.load(), 1);
        QCOMPARE(peer.lastKey.load(), 0x1e);
        QWheelEvent wheel(screen->rect().center(), {}, {}, QPoint(120, 0), {}, {}, Qt::NoScrollPhase, false);
        QApplication::sendEvent(screen, &wheel);
        QTRY_COMPARE(peer.locks.load(), 6);
        QTRY_COMPARE(peer.wheel.load(), (-120 & 0x1ff));

        action->click();
        QTRY_VERIFY(!screen->isVisible() && action->isEnabled());
        QCOMPARE(tile.findChild<QLabel *>("state")->text(), "RDP");
        action->click();
        QTRY_VERIFY(screen->isVisible());
        peer.drop = true;
        QTRY_VERIFY(!screen->isVisible() && action->isEnabled());
        peer.drop = false;
        peer.identity = TestIdentity();
        action->click();
        QTRY_VERIFY(prompt->text().contains("changed"));
        QVERIFY(!accept->isVisible());
        QVERIFY(!screen->isVisible());
    }
};
QTEST_MAIN(RdpTest)
#include "rdp_test.moc"
