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
private slots:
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
