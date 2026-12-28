#include "rdp_peer.h"
#include "workspace.h"
#include "watchdog.h"
#include "keys.h"
#include <QAction>
#include <QThreadPool>
#include <QToolButton>
#include <QLabel>
#include <QBuffer>
#include <QClipboard>
#include <QMimeData>
#include <QLineEdit>
#include <QPushButton>
#include <QTest>
#include <QSignalSpy>

class RdpTest : public QObject {
    Q_OBJECT
    static Profile watchProfile(const RdpPeer &peer) {
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        p.clipboardMode = "shared";
        return p;
    }
private slots:
    void watchdogIdleAndRearm() {
        DesktopWatchdog watch;
        using Mode = DesktopWatchdog::Mode;
        QImage frame(320, 240, QImage::Format_RGB32);
        frame.fill(Qt::black);
        watch.arm(Mode::Idle, 0, {}, true);
        QCOMPARE(watch.observe(40000, {}, true), Mode::Off);
        QCOMPARE(watch.observe(41000, frame, true), Mode::Off);
        QCOMPARE(watch.observe(70999, frame.copy(), true), Mode::Off);
        QCOMPARE(watch.activity(70999), "Active");
        frame.fill(Qt::white);
        QCOMPARE(watch.observe(71000, frame, true), Mode::Off);
        QCOMPARE(watch.observe(100999, frame, true), Mode::Off);
        QCOMPARE(watch.observe(101000, frame.copy(), true), Mode::Idle);
        QCOMPARE(watch.activity(101000), "Idle 30s");
        QCOMPARE(watch.observe(191000, frame, true), Mode::Off);
        QCOMPARE(watch.activity(191000), "Idle 2m");
        watch.arm(Mode::Idle, 200000, frame, true);
        QCOMPARE(watch.observe(229999, frame, true), Mode::Off);
        QCOMPARE(watch.observe(230000, frame, true), Mode::Idle);
    }

    void watchdogChangeUsesCurrentPicture() {
        DesktopWatchdog watch;
        using Mode = DesktopWatchdog::Mode;
        QImage frame(80, 60, QImage::Format_RGB32);
        frame.fill(Qt::black);
        watch.arm(Mode::Change, 0, {}, true);
        QCOMPARE(watch.observe(1, frame, true), Mode::Off);
        frame.fill(Qt::white);
        watch.arm(Mode::Change, 2, frame, true);
        QCOMPARE(watch.observe(3, frame.copy(), true), Mode::Off);
        frame.fill(Qt::black);
        QCOMPARE(watch.observe(4, frame, true), Mode::Change);
        frame.fill(Qt::white);
        QCOMPARE(watch.observe(5, frame, true), Mode::Off);
        watch.arm(Mode::Change, 6, frame, false);
        QCOMPARE(watch.observe(7, frame, false), Mode::Off);
        QCOMPARE(watch.observe(8, frame.copy(), false), Mode::Change);
        watch.arm(Mode::Idle, 9, frame, true);
        watch.arm(Mode::Off, 10, frame, true);
        QCOMPARE(watch.observe(40000, frame, true), Mode::Off);
    }

    void watchChangesOncePerConnection() {
        MemoryStore store;
        RdpPeer peer;
        Tile tile(watchProfile(peer), store);
        tile.show();
        tile.activateWindow();
        auto change = tile.findChild<QAction *>("watchChange");
        auto idle = tile.findChild<QAction *>("watchIdle");
        auto off = tile.findChild<QAction *>("watchOff");
        auto activity = tile.findChild<QLabel *>("activity");
        auto alert = tile.findChild<QToolButton *>("watchAlert");
        QVERIFY(change && idle && off && activity && alert);
        QVERIFY(!change->isEnabled() && !idle->isEnabled() && !alert->isVisible());
        auto connection = tile.findChild<QPushButton *>("connection");
        connection->click();
        QTRY_VERIFY(change->isEnabled());
        QCOMPARE(activity->text(), "Active");
        QVERIFY(off->isChecked());
        idle->trigger();
        QVERIFY(idle->isChecked());
        change->trigger();
        QVERIFY(change->isChecked() && !idle->isChecked());
        QTRY_VERIFY_WITH_TIMEOUT(alert->isVisible(), 2500);
        QVERIFY(off->isChecked() && alert->text().contains("changed"));
        alert->click();
        QTRY_VERIFY(tile.findChild<QWidget *>("screen")->hasFocus());
        QVERIFY(!alert->isVisible());
        idle->trigger();
        connection->click();
        QVERIFY(!change->isEnabled() && !idle->isEnabled() && off->isChecked());
        QVERIFY(!alert->isVisible() && activity->text().isEmpty());
        QTRY_VERIFY(connection->isEnabled());
        connection->click();
        QTRY_VERIFY(change->isEnabled());
        QVERIFY(off->isChecked() && !alert->isVisible());
    }

    void viewOnly() {
        MemoryStore store;
        RdpPeer peer;
        Tile tile(watchProfile(peer), store);
        tile.show();
        tile.activateWindow();
        auto mode = tile.findChild<QAction *>("viewOnly");
        QVERIFY(mode && mode->isCheckable() && !mode->isChecked());
        auto screen = tile.findChild<QWidget *>("screen");
        auto copy = tile.findChild<QPushButton *>("clipboard");
        tile.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible() && copy->isEnabled());
        QTest::mousePress(screen, Qt::LeftButton);
        sendKey(38, true);
        QTRY_COMPARE(peer.presses.load(), 1);
        QTRY_COMPARE(peer.clicks.load(), 1);
        mode->trigger();
        QTRY_COMPARE(peer.releases.load(), 1);
        QTRY_COMPARE(peer.buttonUps.load(), 1);
        QTest::mouseRelease(screen, Qt::LeftButton);
        const auto frames = tile.presentedFrames();
        QTest::mouseClick(screen, Qt::LeftButton);
        screen->setFocus();
        QVERIFY(!screen->hasFocus());
        sendKey(38, true);
        sendKey(38, false);
        QWheelEvent wheel(screen->rect().center(), {}, {}, {120, 0}, Qt::NoButton, {}, Qt::NoScrollPhase, false);
        QApplication::sendEvent(screen, &wheel);
        QApplication::clipboard()->setText("local only");
        QTest::keyClick(screen, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
        QVERIFY(!copy->isEnabled());
        copy->click();
        QTRY_VERIFY(tile.presentedFrames() > frames + 4);
        QCOMPARE(peer.presses.load(), 1);
        QCOMPARE(peer.clicks.load(), 1);
        QCOMPARE(peer.wheel.load(), 0);
        QCOMPARE(peer.offers.load(), 0);
        mode->trigger();
        QTRY_VERIFY(copy->isEnabled());
        QTest::mouseClick(screen, Qt::LeftButton);
        sendKey(38, true);
        sendKey(38, false);
        QTRY_COMPARE(peer.clicks.load(), 2);
        QTRY_COMPARE(peer.releases.load(), 2);
    }

    void viewOnlyCancelsPendingPaste() {
        MemoryStore store;
        RdpPeer peer;
        Tile tile(watchProfile(peer), store);
        tile.show();
        tile.activateWindow();
        auto mode = tile.findChild<QAction *>("viewOnly");
        QVERIFY(mode);
        auto screen = tile.findChild<QWidget *>("screen");
        auto copy = tile.findChild<QPushButton *>("clipboard");
        QApplication::clipboard()->setText("delayed");
        tile.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible() && copy->isEnabled());
        screen->setFocus();
        QTRY_VERIFY(screen->hasFocus());
        peer.holdAck = true;
        QTest::keyClick(screen, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
        QTRY_COMPARE(peer.offers.load(), 1);
        mode->trigger();
        peer.holdAck = false;
        QTRY_COMPARE(peer.transfers.load(), 1);
        QCOMPARE(peer.presses.load(), 0);
        QMutexLocker lock(&peer.clipboardLock);
        QVERIFY(peer.incoming.isEmpty());
        QVERIFY(!copy->isEnabled());
    }

    void screenshot() {
        MemoryStore store;
        RdpPeer peer;
        auto profile = watchProfile(peer);
        Tile tile(profile, store);
        tile.resize(490, 360);
        tile.show();
        auto copy = tile.findChild<QAction *>("copyScreenshot");
        QVERIFY(copy && !copy->isEnabled());
        auto connectButton = tile.findChild<QPushButton *>("connection");
        auto board = QApplication::clipboard();
        board->clear();
        connectButton->click();
        QTRY_VERIFY(copy->isEnabled());
        QTRY_VERIFY(tile.findChild<QPushButton *>("clipboard")->isEnabled());
        QVERIFY(tile.findChild<QWidget *>("screen")->size() != profile.size);
        copy->trigger();
        QTRY_VERIFY(board->mimeData() && board->mimeData()->hasFormat("image/png"));
        auto item = board->mimeData();
        QVERIFY(item->hasFormat("x-kde-passwordManagerHint"));
        auto image = QImage::fromData(item->data("image/png"), "PNG");
        QCOMPARE(image.size(), profile.size);
        QCOMPARE(board->image().size(), profile.size);
        QCOMPARE(image.pixelColor(10, 10).red(), 0x20);
        QCOMPARE(image.pixelColor(10, 10).green(), 0x60);
        QTest::qWait(150);
        QCOMPARE(peer.offers.load(), 0);
        board->setText("ordinary test copy");
        QTRY_COMPARE(peer.offers.load(), 1);
        connectButton->click();
        QVERIFY(!copy->isEnabled());
    }

    void staleScreenshot() {
        MemoryStore store;
        RdpPeer peer;
        auto profile = watchProfile(peer);
        profile.clipboardMode = "none";
        Tile tile(profile, store);
        tile.show();
        auto copy = tile.findChild<QAction *>("copyScreenshot");
        QVERIFY(copy);
        auto connection = tile.findChild<QPushButton *>("connection");
        auto board = QApplication::clipboard();
        connection->click();
        QTRY_VERIFY(copy->isEnabled());
        board->setText("before");
        copy->trigger();
        QCOMPARE(board->text(), "before");
        board->setText("newer copy");
        QVERIFY(QThreadPool::globalInstance()->waitForDone(2000));
        QCoreApplication::processEvents();
        QCOMPARE(board->text(), "newer copy");
        copy->trigger();
        connection->click();
        QVERIFY(QThreadPool::globalInstance()->waitForDone(2000));
        QCoreApplication::processEvents();
        QCOMPARE(board->text(), "newer copy");
    }

    void clipboard_data() {
        QTest::addColumn<QString>("mode");
        for (auto mode : {"focused", "shared", "mac_to_guest", "none"})
            QTest::newRow(mode) << QString(mode);
    }

    void clipboard() {
        QFETCH(QString, mode);
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        p.clipboardMode = mode;
        p.maxBytes = 64;
        Tile tile(p, store);
        tile.show();
        tile.activateWindow();
        auto screen = tile.findChild<QWidget *>("screen");
        auto board = QApplication::clipboard();
        auto sample = [] { return QUuid::createUuid().toString() + QChar(0x2603); };
        board->setText(sample());
        tile.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible());
        if (mode == "none") {
            screen->setFocus();
            board->setText(sample());
            QTest::keyClick(screen, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
            QTest::qWait(150);
            QVERIFY(!peer.clipboard && !peer.offers && !peer.presses);
            return;
        }
        QTRY_VERIFY(peer.clipboard.load());
        QTest::qWait(100);
        QCOMPARE(peer.offers.load(), 0);
        board->setText(sample());
        if (mode == "focused") {
            QTest::qWait(120);
            QCOMPARE(peer.offers.load(), 0);
        } else QTRY_COMPARE(peer.transfers.load(), 1);
        screen->setFocus();
        QTRY_VERIFY(screen->hasFocus());
        int start = peer.transfers;
        auto text = sample() + "\n";
        board->setText(text);
        QTRY_COMPARE(peer.transfers.load(), start + 1);
        {
            QMutexLocker lock(&peer.clipboardLock);
            auto lines = text.trimmed() + "\r\n" + QChar::Null;
            QVERIFY(peer.incoming == QByteArray(reinterpret_cast<const char *>(lines.utf16()), lines.size() * 2));
        }
        board->setText(QString(65, 'x'));
        auto guest = sample();
        {
            QMutexLocker lock(&peer.clipboardLock);
            peer.outgoing = QByteArray(reinterpret_cast<const char *>(guest.utf16()), (guest.size()+1)*2);
            peer.announce = true;
        }
        if (mode == "mac_to_guest") {
            QTest::qWait(200);
            QCOMPARE(peer.requests.load(), 0);
        } else QTRY_VERIFY(board->text() == guest);
        QTest::qWait(100);
        QCOMPARE(peer.offers.load(), start + 1);
    }

    void explicitPaste() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.show();
        tile.activateWindow();
        auto screen = tile.findChild<QWidget *>("screen");
        tile.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible());
        screen->setFocus();
        QTRY_VERIFY(screen->hasFocus());
        auto button = tile.findChild<QPushButton *>("clipboard");
        QVERIFY(button);
        QTRY_VERIFY(button->isEnabled());
        for (auto marker : {"x-kde-passwordManagerHint", "application/x-keepassxc",
                            "application/x-kde-passwordManagerHint", "text/uri-list"}) {
            auto data = new QMimeData;
            data->setText(QUuid::createUuid().toString());
            data->setData(marker, "secret");
            QApplication::clipboard()->setMimeData(data);
            QTest::qWait(80);
            QCOMPARE(peer.offers.load(), 0);
        }
        auto data = new QMimeData;
        data->setText(QUuid::createUuid().toString());
        data->setData("x-kde-passwordManagerHint", "secret");
        QApplication::clipboard()->setMimeData(data);
        peer.holdAck = true;
        button->click();
        QTRY_COMPARE(peer.offers.load(), 1);
        QVERIFY(!button->text().contains("Copied"));
        peer.holdAck = false;
        QTRY_COMPARE(peer.transfers.load(), 1);
        QTRY_VERIFY(button->text().contains("Copied"));
        QCOMPARE(peer.presses.load(), 0);
        peer.holdAck = true;
        QTest::keyClick(screen, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
        QTRY_COMPARE(peer.offers.load(), 2);
        QTest::qWait(100);
        QCOMPARE(peer.presses.load(), 0);
        peer.holdAck = false;
        QTRY_COMPARE(peer.releases.load(), 2);
        QCOMPARE(peer.keyUps[0x2f].load(), 1);
        peer.holdAck = true;
        QTest::keyClick(screen, Qt::Key_P, Qt::ControlModifier | Qt::AltModifier);
        QTRY_COMPARE_WITH_TIMEOUT(peer.offers.load(), 3, 1000);
        // A new copy made before the response cannot take the old paste's place.
        QApplication::clipboard()->setText(QUuid::createUuid().toString());
        peer.holdAck = false;
        QTest::qWait(300);
        QCOMPARE(peer.releases.load(), 2);
        peer.holdAck = true;
        auto offers = peer.offers.load();
        QTest::keyClick(screen, Qt::Key_P, Qt::ControlModifier | Qt::AltModifier);
        QTRY_VERIFY(peer.offers.load() > offers || !button->isEnabled());
        tile.setFocus();
        peer.holdAck = false;
        QTest::qWait(180);
        QCOMPARE(peer.releases.load(), 2);
        screen->setFocus();
        QTest::keyClick(screen, Qt::Key_P, Qt::ControlModifier | Qt::AltModifier);
        QTRY_COMPARE(peer.releases.load(), 5);
        QCOMPARE(peer.keyUps[0x2a].load(), 1);
    }

    void images() {
        MemoryStore store;
        RdpPeer peer;
        Profile p;
        p.host = QHostAddress(QHostAddress::LocalHost).toString();
        p.port = peer.serverPort();
        p.size = QSize(800, 600);
        p.pin = peer.identity.pin();
        Tile tile(p, store);
        tile.show();
        tile.activateWindow();
        auto screen = tile.findChild<QWidget *>("screen");
        tile.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(screen->isVisible());
        screen->setFocus();
        QTRY_VERIFY(screen->hasFocus());
        QImage image(3, 2, QImage::Format_RGB32);
        image.fill(Qt::blue);
        image.setPixelColor(0, 1, Qt::red);
        auto board = QApplication::clipboard();
        auto reflected = image;
        reflected.setPixelColor(0, 0, Qt::red);
        reflected.setPixelColor(0, 1, Qt::blue);
        board->setImage(image);
        QTRY_COMPARE(peer.transfers.load(), 1);
        {
            QMutexLocker lock(&peer.clipboardLock);
            QVERIFY(QImage::fromData(peer.incoming, "PNG").convertToFormat(image.format()) == image);
            peer.format = 8;
            QBuffer bmp(&peer.outgoing);
            QVERIFY(bmp.open(QIODevice::WriteOnly));
            QVERIFY(reflected.save(&bmp, "BMP"));
            peer.outgoing.remove(0, 14);
            peer.announce = true;
        }
        QTRY_VERIFY(board->image().convertToFormat(image.format()) == reflected);
        QTest::qWait(150);
        QCOMPARE(peer.offers.load(), 1);
    }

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
