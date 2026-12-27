#include "rdp_peer.h"
#include "tile.h"
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QTest>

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
