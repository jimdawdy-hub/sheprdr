#include "workspace.h"
#include "fakes.h"
#include "keys.h"
#include "rdp_peer.h"
#include <QAction>
#include <QLabel>
#include <QDialog>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QScrollArea>
#include <QScrollBar>
#include <QTest>
#include <QToolButton>

class LayoutTest : public QObject {
    Q_OBJECT
    static QList<Profile> desks(int count = 4) {
        QList<Profile> result;
        for (int i = 0; i < count; ++i) {
            Profile p;
            p.id = p.label = QString("Lab %1").arg(i + 1);
            p.size = QSize(800, 600);
            if (i % 2) p.app = "Desktop";
            result.append(p);
        }
        return result;
    }
    static void press(QWidget &parent, const char *name) {
        auto button = parent.findChild<QToolButton *>(name);
        QVERIFY2(button, name);
        button->click();
    }
    static int shown(Workspace &window) {
        int count = 0;
        for (auto tile : window.findChildren<Tile *>()) count += tile->isVisible();
        return count;
    }
    static QList<Profile> withServer(RdpPeer &peer) {
        auto profiles = desks(3);
        profiles[0].host = QHostAddress(QHostAddress::LocalHost).toString();
        profiles[0].port = peer.serverPort();
        profiles[0].pin = peer.identity.pin();
        return profiles;
    }
    static void openFirst(Workspace &window) {
        window.show();
        window.activateWindow();
        auto screen = window.findChild<QWidget *>("screen");
        window.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible());
        QTest::mouseClick(screen, Qt::LeftButton);
        QTRY_VERIFY(screen->hasFocus());
    }
private slots:
    void paletteRelease_data() {
        QTest::addColumn<bool>("delivered");
        QTest::newRow("palette") << true;
        QTest::newRow("outside") << false;
    }

    void paletteRelease() {
        QFETCH(bool, delivered);
        MemoryStore store;
        RdpPeer peer;
        Workspace window(withServer(peer), store);
        openFirst(window);
        auto screen = window.findChild<QWidget *>("screen");
        QKeyEvent open(QEvent::KeyPress, Qt::Key_K, Qt::ControlModifier | Qt::AltModifier, 45, 0, 0);
        QApplication::sendEvent(screen, &open);
        auto modal = window.findChild<QDialog *>();
        QVERIFY(modal);
        auto field = modal->findChild<QLineEdit *>();
        QVERIFY(field);
        QTRY_VERIFY(field->hasFocus());
        if (delivered) {
            QKeyEvent up(QEvent::KeyRelease, Qt::Key_K, Qt::ControlModifier | Qt::AltModifier, 45, 0, 0);
            QApplication::sendEvent(field, &up);
        }
        QTest::keyClick(field, Qt::Key_Escape);
        QTRY_VERIFY(!window.findChild<QDialog *>());
        window.activateWindow();
        QTRY_VERIFY(screen->hasFocus());
        for (auto type : {QEvent::KeyPress, QEvent::KeyRelease}) {
            QKeyEvent key(type, Qt::Key_K, {}, 45, 0, 0);
            QApplication::sendEvent(screen, &key);
        }
        QTRY_COMPARE(peer.presses.load(), 1);
        QTRY_COMPARE_WITH_TIMEOUT(peer.releases.load(), 1, 450);
    }

    void popOutExit() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        auto tiles = window.findChildren<Tile *>();
        auto mods = Qt::ControlModifier | Qt::AltModifier;
        QTest::keyClick(&window, Qt::Key_O, mods);
        QTest::keyClick(&window, Qt::Key_2, mods);
        QTest::keyClick(&window, Qt::Key_O, mods);
        QVERIFY(tiles[0]->isWindow() && tiles[1]->isWindow());
        window.close();
        QTRY_VERIFY_WITH_TIMEOUT(!tiles[0]->isVisible() && !tiles[1]->isVisible(), 300);
    }

    void hostsDoubleClick() {
        MemoryStore store;
        RdpPeer peer;
        Workspace window(withServer(peer), store);
        window.show();
        press(window, "sidebar");
        auto list = window.findChild<QListWidget *>("hosts");
        QTRY_VERIFY(list->isVisible());
        auto point = list->visualItemRect(list->item(0)).center();
        QTest::mouseClick(list->viewport(), Qt::LeftButton, {}, point);
        QTest::mouseDClick(list->viewport(), Qt::LeftButton, {}, point);
        QTest::mouseRelease(list->viewport(), Qt::LeftButton, {}, point);
        QTRY_VERIFY_WITH_TIMEOUT(window.findChild<QWidget *>("screen")->isVisible(), 1500);
        QCOMPARE(list->currentRow(), 0);
    }

    void layoutFocus_data() {
        QTest::addColumn<int>("key");
        QTest::newRow("pop") << int(Qt::Key_O);
        QTest::newRow("pinned-split") << int(Qt::Key_S);
    }

    void layoutFocus() {
        QFETCH(int, key);
        MemoryStore store;
        RdpPeer peer;
        Workspace window(withServer(peer), store);
        openFirst(window);
        auto tiles = window.findChildren<Tile *>();
        for (auto tile : tiles.mid(1)) tile->findChild<QAction *>("pin")->trigger();
        auto screen = tiles[0]->findChild<QWidget *>("screen");
        QTest::keyClick(screen, Qt::Key(key), Qt::ControlModifier | Qt::AltModifier);
        QCoreApplication::processEvents();
        auto focus = key == Qt::Key_O ? tiles[0]->window()->focusWidget() : window.focusWidget();
        QVERIFY(!qobject_cast<QAbstractButton *>(focus));
        if (key == Qt::Key_O) QCOMPARE(focus, screen);
        else QCOMPARE(focus, &window);
        if (focus) QTest::keyClick(focus, Qt::Key_Space);
        QCOMPARE(tiles[0]->findChild<QPushButton *>("connection")->text(), "Disconnect");
    }

    void dockFromPopout() {
        MemoryStore store;
        RdpPeer peer;
        Workspace window(withServer(peer), store);
        openFirst(window);
        auto tiles = window.findChildren<Tile *>();
        auto screen = tiles[0]->findChild<QWidget *>("screen");
        const auto mods = Qt::ControlModifier | Qt::AltModifier;
        QTest::keyClick(screen, Qt::Key_O, mods);
        tiles[0]->activateWindow();
        QTRY_VERIFY(screen->hasFocus());
        QTest::keyClick(screen, Qt::Key_2, mods);
        QTRY_VERIFY_WITH_TIMEOUT(window.isActiveWindow() && !screen->hasFocus(), 800);
        sendKey(38, true);
        sendKey(38, false);
        QTest::qWait(100);
        QCOMPARE(peer.presses.load(), 0);
    }

    void modalShortcuts() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        auto tile = window.findChild<Tile *>();
        const auto mods = Qt::ControlModifier | Qt::AltModifier;
        QTest::keyClick(&window, Qt::Key_O, mods);
        QVERIFY(tile->isWindow());
        QTest::keyClick(tile, Qt::Key_K, mods);
        auto palette = QApplication::activeModalWidget();
        QVERIFY(palette);
        QTest::keyClick(palette, Qt::Key_O, mods);
        QVERIFY(tile->isWindow());
    }

    void unzoomOutsidePair() {
        MemoryStore store;
        RdpPeer peer;
        Workspace window(withServer(peer), store);
        openFirst(window);
        auto tiles = window.findChildren<Tile *>();
        for (auto tile : tiles.mid(1)) tile->findChild<QAction *>("pin")->trigger();
        const auto mods = Qt::ControlModifier | Qt::AltModifier;
        QTest::keyClick(&window, Qt::Key_S, mods);
        QTest::keyClick(&window, Qt::Key_1, mods);
        auto screen = tiles[0]->findChild<QWidget *>("screen");
        QTRY_VERIFY(screen->hasFocus());
        QTest::keyClick(screen, Qt::Key_Z, mods);
        QVERIFY(!screen->isVisible());
        QVERIFY(window.hasFocus());
    }

    void zoom() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        QTest::keyClick(&window, Qt::Key_Z, Qt::ControlModifier | Qt::AltModifier);
        QTRY_COMPARE_WITH_TIMEOUT(shown(window), 1, 300);
        press(window, "grid");
        QTRY_COMPARE(shown(window), 4);
        press(window, "zoom");
        QTRY_COMPARE(shown(window), 1);
        press(window, "zoom");
        QCOMPARE(shown(window), 4);
    }

    void filmstrip() {
        MemoryStore store;
        Workspace window(desks(12), store);
        window.resize(930, 660);
        window.show();
        auto tiles = window.findChildren<Tile *>();
        QVERIFY(window.findChild<QToolButton *>("hero"));
        press(window, "hero");
        auto strip = window.findChild<QScrollArea *>("filmstrip");
        QVERIFY(strip);
        QTRY_VERIFY(strip->horizontalScrollBar()->maximum() > 0);
        QCOMPARE(shown(window), 1);
        auto next = strip->findChild<QToolButton *>("thumbnail");
        QVERIFY(next);
        next->click();
        QTRY_VERIFY(tiles.at(1)->isVisible());
        QVERIFY(!tiles.first()->isVisible());
    }

    void splitPins() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        const auto tiles = window.findChildren<Tile *>();
        for (auto tile : tiles.mid(1)) {
            auto pin = tile->findChild<QAction *>("pin");
            QVERIFY(pin);
            pin->trigger();
        }
        press(window, "split");
        QCOMPARE(shown(window), 2);
        QVERIFY(tiles[2]->isVisible() && tiles[3]->isVisible());
        press(window, "grid");
        QCOMPARE(shown(window), 4);
    }

    void separateWindow() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        auto first = window.findChild<Tile *>();
        QVERIFY(window.findChild<QToolButton *>("pop"));
        press(window, "pop");
        QTRY_VERIFY(first->window() != &window);
        QVERIFY(first->isVisible());
        first->window()->close();
        QTRY_VERIFY(first->isVisible() && first->window() == &window);
        QCOMPARE(shown(window), 4);
    }

    void hosts() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        auto list = window.findChild<QListWidget *>("hosts");
        QVERIFY(list);
        press(window, "sidebar");
        QVERIFY(list->isVisible());
        QCOMPARE(list->count(), 4);
        press(window, "offline");
        QCOMPARE(shown(window), 0);
        QCOMPARE(list->count(), 4);
        press(window, "offline");
        QCOMPARE(shown(window), 4);
        press(window, "zoom");
        QTest::keyClick(&window, Qt::Key_3, Qt::ControlModifier | Qt::AltModifier);
        QTRY_VERIFY(window.findChildren<Tile *>()[2]->isVisible());
    }

    void paletteSwitch() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        window.activateWindow();
        QTest::keyClick(&window, Qt::Key_K, Qt::ControlModifier | Qt::AltModifier);
        auto palette = window.findChild<QDialog *>();
        QVERIFY(palette);
        auto input = palette->findChild<QLineEdit *>();
        QVERIFY(input);
        input->setText("Hero");
        QTest::keyClick(input, Qt::Key_Return);
        QTRY_COMPARE(shown(window), 1);
        press(window, "commands");
        QTRY_VERIFY(QApplication::activeModalWidget());
        input = QApplication::activeModalWidget()->findChild<QLineEdit *>();
        QVERIFY(input);
        input->setText("Lab 3");
        QTest::keyClick(input, Qt::Key_Return);
        QTRY_VERIFY(window.findChildren<Tile *>()[2]->isVisible());
    }

    void customReleaseTakesPriority() {
        MemoryStore store;
        Workspace window(desks(), store);
        window.show();
        window.setProperty("releaseKey", QVariant::fromValue(
            QKeyCombination(Qt::ControlModifier | Qt::AltModifier, Qt::Key_H)));
        QTest::keyClick(&window, Qt::Key_H, Qt::ControlModifier | Qt::AltModifier);
        QCOMPARE(shown(window), 4);
    }

    void liveSwitch() {
        RdpPeer first, second;
        MemoryStore store;
        auto profiles = desks(3);
        for (int i : {0, 2}) {
            auto &p = profiles[i];
            auto &peer = i ? second : first;
            p.host = QHostAddress(QHostAddress::LocalHost).toString();
            p.port = peer.serverPort();
            p.pin = peer.identity.pin();
        }
        Workspace window(profiles, store);
        window.show();
        window.activateWindow();
        auto tiles = window.findChildren<Tile *>();
        auto a = tiles[0]->findChild<QWidget *>("screen");
        auto b = tiles[2]->findChild<QWidget *>("screen");
        for (int i : {0, 2}) tiles[i]->findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(a->isVisible() && b->isVisible());
        QTest::mouseClick(a, Qt::LeftButton);
        QTRY_VERIFY(a->hasFocus());
        sendKey(38, true);
        QTRY_COMPARE(first.presses.load(), 1);
        QTest::keyClick(a, Qt::Key_2, Qt::ControlModifier | Qt::AltModifier);
        QTRY_VERIFY_WITH_TIMEOUT(b->hasFocus(), 500);
        QTRY_COMPARE(first.releases.load(), 1);
        sendKey(56, true);
        sendKey(56, false);
        QTRY_COMPARE(second.releases.load(), 1);
        QCOMPARE(first.presses.load(), 1);
        // A view-only screen cannot take focus. Switching to its tile must
        // still release the previous desktop and leave keyboard input local.
        a->setEnabled(false);
        QTest::keyClick(b, Qt::Key_1, Qt::ControlModifier | Qt::AltModifier);
        QTRY_VERIFY_WITH_TIMEOUT(tiles[0]->hasFocus(), 500);
        sendKey(38, true);
        sendKey(38, false);
        QTest::qWait(120);
        QCOMPARE(second.presses.load(), 1);
        a->setEnabled(true);
        QTest::mouseClick(b, Qt::LeftButton);
        QTest::keyClick(b, Qt::Key_Z, Qt::ControlModifier | Qt::AltModifier);
        QTRY_VERIFY(!a->isVisible() && b->isVisible());
        QCOMPARE(tiles[2]->findChild<QPushButton *>("connection")->text(), "Disconnect");
        press(window, "pop");
        QTRY_VERIFY(b->isVisible() && b->window() != &window);
        b->window()->close();
        QTRY_VERIFY(b->window() == &window && b->isVisible());
        QCOMPARE(tiles[2]->findChild<QPushButton *>("connection")->text(), "Disconnect");
    }
};
QTEST_MAIN(LayoutTest)
#include "layout_test.moc"
