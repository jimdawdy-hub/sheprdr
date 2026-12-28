#include "fakes.h"
#include "discovery.h"
#include "workspace.h"
#include "rdp_peer.h"
#include "keys.h"
#include <QLineEdit>
#include <QClipboard>
#include <QCheckBox>
#include <QDialog>
#include <QMimeData>
#include <QAction>
#include "stream_probe.h"
#include "sunshine_http.h"
extern "C" {
#include <sheprdr_sunshine.h>
}
#include <QLabel>
#include <QPushButton>
#include <QRegularExpression>
#include <QToolButton>
#include <sheprdr_rdp.h>
#include <QTcpSocket>
#include <QTest>
#include <QDir>
#include <QElapsedTimer>
#include <QTimer>
#include <time.h>
#include <csignal>

static std::atomic_bool streamAudio, rdpAudio;
extern "C" {
void __real_sheprdr_moonlight_set_audio(SheprdrMoonlightSession *, SheprdrMoonlightAudio, void *);
void __wrap_sheprdr_moonlight_set_audio(SheprdrMoonlightSession *s, SheprdrMoonlightAudio cb, void *ctx) {
    streamAudio = cb != nullptr;
    __real_sheprdr_moonlight_set_audio(s, cb, ctx);
}
SheprdrRDPSession *__real_sheprdr_rdp_start_tile(const SheprdrRDPOptions *);
SheprdrRDPSession *__wrap_sheprdr_rdp_start_tile(const SheprdrRDPOptions *options) {
    rdpAudio = options->audio.receive != nullptr;
    return __real_sheprdr_rdp_start_tile(options);
}
SheprdrRDPSession *__real_sheprdr_rdp_start(const SheprdrRDPOptions *);
SheprdrRDPSession *__wrap_sheprdr_rdp_start(const SheprdrRDPOptions *options) {
    rdpAudio = options->audio.receive != nullptr;
    return __real_sheprdr_rdp_start(options);
}
}

static qint64 cpuTime(clockid_t clock) {
    timespec value{};
    if (clock_gettime(clock, &value)) qFatal("Cannot measure process CPU time");
    return value.tv_sec * 1000000000LL + value.tv_nsec;
}

static void settle(int ms) {
    QEventLoop loop;
    QTimer::singleShot(ms, Qt::PreciseTimer, &loop, &QEventLoop::quit);
    loop.exec();
}

class LiveTest : public QObject {
    Q_OBJECT
    QProcess server;
    Profile stream;

    bool listening() {
        QTcpSocket socket;
        socket.connectToHost(QHostAddress::LocalHost, stream.port);
        return socket.waitForConnected(100);
    }

    void sample(Workspace &window, bool rdp, bool sunshine) {
        const auto tiles = window.findChildren<Tile *>();
        QCOMPARE(tiles.size(), 2);
        auto left = tiles.first(), right = tiles.last();
        clockid_t helper{};
        if (sunshine) {
            // The isolated PID namespace contains only this test and its dependencies.
            for (const auto &dir : QDir("/proc").entryInfoList(QDir::Dirs)) {
                auto exe = QFileInfo(dir.filePath() + "/exe").symLinkTarget();
                if (exe.endsWith("/sheprdr-moonlight-helper")) {
                    QCOMPARE(clock_getcpuclockid(dir.fileName().toInt(), &helper), 0);
                    break;
                }
            }
            QVERIFY(helper != 0);
        }
        const auto clientCpu = [&] {
            return cpuTime(CLOCK_PROCESS_CPUTIME_ID) + (sunshine ? cpuTime(helper) : 0);
        };
        settle(2000);
        for (int i = 0; i < 5; ++i) {
            auto l = left->presentedFrames(), r = right->presentedFrames();
            auto cpu = clientCpu();
            QElapsedTimer clock;
            clock.start();
            settle(5000);
            auto ns = clock.nsecsElapsed();
            auto percent = (clientCpu() - cpu) * 100.0 / ns;
            const double a = (left->presentedFrames() - l) * 1e9 / ns;
            const double b = (right->presentedFrames() - r) * 1e9 / ns;
            qInfo("[bench] RDP %.2f fps, Sunshine %.2f fps, CPU %.2f%%", a, b, percent);
            QCOMPARE(a > 0, rdp);
            QCOMPARE(b > 0, sunshine);
        }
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
        env.remove("WAYLAND_DISPLAY");
        env.insert("QT_QPA_PLATFORM", "xcb");
        env.insert("XDG_SESSION_TYPE", "x11");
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
        // The sandbox contains no render devices. Software must be automatic.
        QCOMPARE(tile.findChild<QLabel *>("state")->text(), "Sunshine · Software");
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
        QApplication::clipboard()->setText(QUuid::createUuid().toString());
        QTest::keyClick(screen, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
        QTRY_COMPARE_WITH_TIMEOUT(probe.typed.load(), 1, 1200);
        QCOMPARE(probe.presses.load(), 1);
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
        QVERIFY(testDesktop(stream.host, stream.port, true).contains("Sunshine responded"));
        MemoryStore store;
        RdpPeer peer;
        Profile rdp;
        rdp.label = "Lab";
        rdp.host = "127.0.0.1";
        rdp.port = peer.serverPort();
        rdp.size = QSize(1280, 720);
        rdp.pin = peer.identity.pin();
        rdp.username = "alex";
        Profile studio = stream;
        bool fixture = QFile::exists("/client/cliphub-linux");
        QProcess owner;
        auto env = QProcessEnvironment::systemEnvironment();
        env.insert("DISPLAY", ":72");
        env.insert("XDG_SESSION_TYPE", "x11");
        env.insert("XDG_SESSION_ID", "fixture");
        env.insert("QT_QPA_PLATFORM", "xcb");
        env.remove("WAYLAND_DISPLAY");
        if (fixture) {
            studio.id = "studio";
            studio.sshTarget = "studio.example";
            studio.sessionType = "x11";
            studio.clipboardSession = "fixture";
            owner.setProcessEnvironment(env);
            owner.start("/client/cliphub-linux", {"owner", "x11"});
            QVERIFY(owner.waitForStarted());
        }
        Workspace window({rdp, studio}, store);
        window.show();
        window.activateWindow();
        auto screens = window.findChildren<QWidget *>("screen");
        auto connect = window.findChildren<QPushButton *>("connection");
        auto accept = window.findChildren<QPushButton *>("accept");
        auto messages = window.findChildren<QLabel *>("message");
        QCOMPARE(screens.size(), 2);
        auto left = screens.first(), right = screens.last();
        const auto speakers = window.findChildren<QToolButton *>("listen");
        QCOMPARE(speakers.size(), 2);
        for (auto button : speakers) QVERIFY(!button->isChecked() && !button->isEnabled());
        connect.last()->click();
        QRegularExpression pin(R"(PIN (\d{4}))");
        QTRY_VERIFY(pin.match(messages.last()->text()).hasMatch());
        server.write(pin.match(messages.last()->text()).captured(1).toLatin1() + "\n");
        QTRY_VERIFY(accept.last()->isVisible());
        accept.last()->click();
        QTRY_VERIFY_WITH_TIMEOUT(right->isVisible(), 15000);
        QTRY_VERIFY(speakers.last()->isEnabled());
        QVERIFY(!streamAudio && !speakers.last()->isChecked());
        QTest::mouseClick(right, Qt::LeftButton);
        QVERIFY(right->hasFocus());
        connect.first()->click();
        auto secret = window.findChild<QLineEdit *>();
        QTRY_VERIFY(secret->isVisible());
        QVERIFY(right->hasFocus());
        auto menu = right->parentWidget();
        auto shot = menu->findChild<QAction *>("copyScreenshot");
        auto watch = menu->findChild<QAction *>("viewOnly");
        QVERIFY(shot && watch);
        watch->trigger();
        QVERIFY(!right->isEnabled());
        shot->trigger();
        QTRY_COMPARE(QApplication::clipboard()->image().size(), studio.size);
        watch->trigger();
        QTest::mouseClick(right, Qt::LeftButton);
        QTRY_VERIFY(right->hasFocus());
        secret->setText(QUuid::createUuid().toString());
        accept.first()->click();
        QTRY_VERIFY(left->isVisible());
        QVERIFY(rdpAudio.load());
        speakers.last()->click();
        QTRY_VERIFY(streamAudio.load());
        auto tile = right->parentWidget();
        tile->hide();
        QTRY_VERIFY(!streamAudio.load());
        tile->show();
        QTRY_VERIFY(streamAudio.load());
        QTest::mouseClick(right, Qt::LeftButton);
        QTRY_VERIFY(speakers.first()->isEnabled());
        QVERIFY(!speakers.first()->isChecked());
        speakers.first()->click();
        QVERIFY(speakers.first()->isChecked() && speakers.last()->isChecked());
        QVERIFY(right->hasFocus());
        const auto shortcuts = Qt::ControlModifier | Qt::AltModifier;
        QTest::keyClick(right, Qt::Key_H, shortcuts);
        QTRY_VERIFY(!left->isVisible() && right->hasFocus());
        QTest::keyClick(right, Qt::Key_1, shortcuts);
        QTRY_VERIFY(left->hasFocus() && !right->isVisible());
        QTest::keyClick(left, Qt::Key_2, shortcuts);
        QTRY_VERIFY(right->hasFocus() && !left->isVisible());
        QTest::keyClick(right, Qt::Key_S, shortcuts);
        QTRY_VERIFY(left->isVisible() && right->hasFocus());
        QTest::keyClick(right, Qt::Key_G, shortcuts);
        if (QGuiApplication::platformName() == "wayland") {
            auto keyboard = window.findChild<QLabel *>("keyboard");
            QTRY_VERIFY(keyboard->text().contains("Shortcuts remote"));
            auto before = probe.releases.load();
            QCOMPARE(shortcut({"key", "Super_L"}), 0);
            QTRY_COMPARE(probe.releases.load(), before + 1);
            QCOMPARE(probe.lastKey.load(), 0x805b);
            QCOMPARE(shortcut({"keydown", "Alt_L", "key", "Tab"}), 0);
            QTRY_COMPARE(probe.releases.load(), before + 2);
            QCOMPARE(probe.lastKey.load(), 0x8009);
            QCOMPARE(probe.modifiers.load(), 4);
            QCOMPARE(shortcut({"keyup", "Alt_L"}), 0);
            QTRY_COMPARE(probe.releases.load(), before + 3);
            QCOMPARE(peer.presses.load(), 0);
            for (int i = 0; i < 8; ++i) {
                QTest::mouseClick(left, Qt::LeftButton);
                QTest::mouseClick(right, Qt::LeftButton);
            }
            QTRY_VERIFY(keyboard->text().contains("Shortcuts remote"));
            QCOMPARE(shortcut({"key", "ctrl+shift+space"}), 0);
            QTRY_COMPARE(probe.releases.load(), before + 6);
            QVERIFY(right->hasFocus());
            QCOMPARE(shortcut({"key", "ctrl+alt+shift+z"}), 0);
            QTRY_VERIFY(!right->hasFocus());
            QTRY_COMPARE(probe.releases.load(), before + 9);
            QCOMPARE(probe.presses.load(), before + 9);
            QCOMPARE(probe.modifiers.load(), 0);
            QTest::mouseClick(right, Qt::LeftButton);
            QTRY_VERIFY(keyboard->text().contains("Shortcuts remote"));
        }
        if (fixture) {
            auto buttons = window.findChildren<QPushButton *>("clipboard");
            QCOMPARE(buttons.size(), 2);
            QTRY_VERIFY_WITH_TIMEOUT(buttons.last()->isEnabled(), 3000);
            auto board = QApplication::clipboard();
            auto hash = [](QString text) {
                return QCryptographicHash::hash(text.toUtf8(), QCryptographicHash::Sha256);
            };
            auto remote = [&]() -> QByteArray {
                QProcess observer;
                observer.setProcessEnvironment(env);
                observer.start("/client/pattern", {"--clipboard"});
                if (!observer.waitForFinished(2000)) return {};
                return observer.readAllStandardOutput();
            };
            // Start a new focus lease with the guest deliberately delayed.
            QTest::mouseClick(left, Qt::LeftButton);
            QTest::qWait(200);
            QVERIFY(owner.processId() > 0 && ::kill(owner.processId(), SIGSTOP) == 0);
            QTest::mouseClick(right, Qt::LeftButton);
            auto token = QUuid::createUuid().toString();
            board->setText(token);
            QTest::qWait(200);
            QVERIFY(owner.processId() > 0 && ::kill(owner.processId(), SIGCONT) == 0);
            QTRY_VERIFY(remote() == hash(token));
            QCOMPARE(peer.offers.load(), 0);
            auto data = new QMimeData;
            auto privateCopy = QUuid::createUuid().toString();
            data->setText(privateCopy);
            data->setData("x-kde-passwordManagerHint", "secret");
            board->setMimeData(data);
            QTest::qWait(300);
            QVERIFY(remote() == hash(token));
            auto before = probe.presses.load();
            buttons.last()->click();
            QTRY_VERIFY(buttons.last()->text().contains("Copied"));
            QVERIFY(remote() == hash(privateCopy));
            QCOMPARE(probe.presses.load(), before);
            QTest::keyClick(right, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
            QTRY_COMPARE(probe.releases.load(), before + 2);
            QCOMPARE(probe.modifiers.load(), 0);
            QProcess copy;
            copy.setProcessEnvironment(env);
            copy.start("/client/pattern", {"--clipboard", "--copy"});
            QVERIFY(copy.waitForReadyRead(2000));
            auto expected = copy.readAllStandardOutput();
            QTRY_VERIFY(hash(board->text()) == expected);
            QTest::qWait(400);
            bool guestStillOwns = copy.state() == QProcess::Running;
            QCOMPARE(peer.offers.load(), 0);
            QTest::mouseClick(left, Qt::LeftButton);
            board->setText(QUuid::createUuid().toString());
            QTRY_COMPARE(peer.transfers.load(), 1);
            QTest::qWait(250);
            auto selection = QUuid::createUuid().toString();
            {
                QMutexLocker lock(&peer.clipboardLock);
                peer.outgoing = QByteArray(reinterpret_cast<const char *>(selection.utf16()),
                                           (selection.size()+1)*2);
                peer.announce = true;
            }
            QTRY_VERIFY(board->text() == selection);
            QTest::qWait(400);
            QCOMPARE(peer.offers.load(), 1);
            QVERIFY(guestStillOwns);
            QVERIFY(remote() == expected);
            QTest::mouseClick(right, Qt::LeftButton);
            QTRY_VERIFY(buttons.last()->isEnabled());
            QTest::qWait(150);
            QVERIFY(owner.processId() > 0 && ::kill(owner.processId(), SIGSTOP) == 0);
            QTest::keyClick(right, Qt::Key_P, Qt::ControlModifier | Qt::AltModifier);
            QTRY_VERIFY(!buttons.last()->isEnabled());
            QTest::mouseClick(left, Qt::LeftButton);
            QVERIFY(owner.processId() > 0 && ::kill(owner.processId(), SIGCONT) == 0);
            QTest::qWait(350);
            QCOMPARE(probe.presses.load(), before + 2);
            QCOMPARE(peer.presses.load(), 0);
            QTest::mouseClick(right, Qt::LeftButton);
            copy.kill();
            copy.waitForFinished();
            auto banner = window.findChild<QPushButton *>("broadcast");
            QVERIFY(banner);
            banner->click();
            auto choose = window.findChild<QDialog *>("chooseDesktops");
            QVERIFY(choose);
            QTRY_VERIFY(choose->isVisible());
            auto choices = choose->findChildren<QCheckBox *>();
            QCOMPARE(choices.size(), 2);
            for (auto box : choices) box->click();
            choose->findChild<QPushButton *>("start")->click();
            QTRY_VERIFY(left->hasFocus() && banner->text().contains("Esc"));
            auto next = QUuid::createUuid().toString();
            board->setText(next);
            QTest::qWait(250);
            QCOMPARE(peer.offers.load(), 1);
            QVERIFY(remote() != hash(next));
            sendKey(38, true);
            sendKey(38, false);
            QTRY_COMPARE(probe.releases.load(), before + 3);
            QTRY_COMPARE(peer.releases.load(), 1);
            QTest::keyClick(left, Qt::Key_V, Qt::ControlModifier | Qt::AltModifier);
            QTRY_COMPARE(peer.releases.load(), 3);
            QTRY_COMPARE(probe.releases.load(), before + 5);
            QVERIFY(remote() == hash(next));
            QTest::keyClick(left, Qt::Key_Escape);
            QVERIFY(!banner->text().contains("Esc"));
            peer.releases = 0;
            peer.presses = 0;
            QTest::mouseClick(right, Qt::LeftButton);
            owner.kill();
            owner.waitForFinished();
        }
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
        QVERIFY(!speakers.first()->isChecked() && !speakers.first()->isEnabled());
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
        QVERIFY(!speakers.last()->isChecked() && !speakers.last()->isEnabled());
        connect.last()->click();
        QTRY_VERIFY_WITH_TIMEOUT(right->isVisible(), 15000);
        QTest::mouseClick(right, Qt::LeftButton);
        sendKey(37, true);
        QTRY_COMPARE(probe.presses.load(), presses + 4);
        auto streamTile = right->parentWidget();
        QVERIFY(QMetaObject::invokeMethod(streamTile, "prepareForSleep", Q_ARG(bool, true)));
        QTRY_VERIFY(!right->isVisible());
        QVERIFY(QMetaObject::invokeMethod(streamTile, "prepareForSleep", Q_ARG(bool, false)));
        QTRY_VERIFY_WITH_TIMEOUT(right->isVisible(), 15000);
        QTest::mouseClick(right, Qt::LeftButton);
        sendKey(37, true);
        QTRY_COMPARE(probe.presses.load(), presses + 5);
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
        auto doctor = right->parentWidget()->findChild<QPushButton *>("doctor");
        QTRY_VERIFY(doctor && doctor->isVisible());
        doctor->click();
        auto report = window.findChild<QLabel *>("doctorReport");
        QVERIFY(report);
        QTRY_VERIFY_WITH_TIMEOUT(report->text().contains("desktop service."), 5000);
        auto retry = window.findChild<QPushButton *>("retryDesktop");
        QVERIFY(retry);
        retry->click();
        QTRY_COMPARE(connect.last()->text(), "Reconnect");
        QVERIFY(left->isVisible());
    }

    void measure() {
        // Keep server work out of this process's CPU time.
        QProcess source;
        source.start("/client/rdp_source");
        QVERIFY(source.waitForReadyRead(5000));
        auto endpoint = source.readLine().trimmed().split(' ');
        QCOMPARE(endpoint.size(), 2);
        Profile rdp;
        rdp.label = "Lab";
        rdp.host = "127.0.0.1";
        rdp.port = endpoint.first().toUShort();
        rdp.pin = endpoint.last();
        rdp.size = stream.size;
        MemoryStore store;
        Workspace window({rdp, stream}, store);
        window.show();
        window.activateWindow();
        auto screens = window.findChildren<QWidget *>("screen");
        auto connect = window.findChildren<QPushButton *>("connection");
        auto accept = window.findChildren<QPushButton *>("accept").last();
        auto message = window.findChildren<QLabel *>("message").last();
        connect.first()->click();
        QTRY_VERIFY(screens.first()->isVisible());
        sample(window, true, false);
        connect.last()->click();
        QRegularExpression pin(R"(PIN (\d{4}))");
        QTRY_VERIFY(pin.match(message->text()).hasMatch());
        server.write(pin.match(message->text()).captured(1).toLatin1() + "\n");
        QTRY_VERIFY(accept->isVisible());
        accept->click();
        QTRY_VERIFY_WITH_TIMEOUT(screens.last()->isVisible(), 15000);
        sample(window, true, true);
        connect.first()->click();
        QTRY_VERIFY(connect.first()->isEnabled());
        source.terminate();
        QVERIFY(source.waitForFinished(5000));
        sample(window, false, true);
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
