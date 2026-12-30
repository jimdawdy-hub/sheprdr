#include "linux/media_privacy.h"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusVirtualObject>
#include <QElapsedTimer>
#include <QFile>
#include <QProcess>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <memory>
#include <unistd.h>

namespace {
const QString login = "org.freedesktop.login1";
const QString manager = login + ".Manager";
const QString session = login + ".Session";
const QString properties = "org.freedesktop.DBus.Properties";
const QString root = "/org/freedesktop/login1";
const QString current = root + "/session/c2";
const QString plasma = "org.freedesktop.ScreenSaver";
const QString gnome = "org.gnome.ScreenSaver";

// No service directories, activation or connections to either host bus.
class PrivateBus : public QProcess {
    // The package builder's nested TMPDIR can exceed the Unix socket path limit.
    QTemporaryDir dir{"/tmp/sheprdr-bus-XXXXXX"};
public:
    QByteArray startBus() {
        QFile config(dir.filePath("bus.conf"));
        if (!config.open(QIODevice::WriteOnly)) return {};
        config.write("<busconfig><listen>unix:tmpdir=" + dir.path().toUtf8() +
                     "</listen><policy context='default'><allow own='*'/>"
                     "<allow send_destination='*'/><allow receive_sender='*'/></policy></busconfig>");
        config.close();
        start("dbus-daemon", {"--nofork", "--print-address=1", "--config-file=" + config.fileName()});
        return waitForReadyRead(3000) ? readLine().trimmed() : QByteArray();
    }

    ~PrivateBus() override {
        if (state() == Running) {
            terminate();
            waitForFinished();
        }
    }
};

struct Desktop : QDBusVirtualObject {
    QVariantMap state{{"Active", true}, {"LockedHint", false}, {"Type", "wayland"},
                      {"State", "active"}, {"Remote", false}, {"Id", "c2"}};
    uint uid = getuid();
    bool sleeping = false, locked = false, noPid = false, stall = false;
    bool delay = false;
    QDBusMessage pending;
    int pidQueries = 0, idQueries = 0, saverQueries = 0;
    QString saver = plasma, path = "/ScreenSaver";
    QString introspect(const QString &) const override { return {}; }

    bool handleMessage(const QDBusMessage &m, const QDBusConnection &bus) override {
        const auto args = m.arguments();
        const auto method = m.member();
        if (m.path() == root && m.interface() == manager) {
            if (method == "GetSessionByPID" && m.signature() == "u" &&
                args.first().toUInt() == QCoreApplication::applicationPid()) {
                ++pidQueries;
                if (stall) return true;
                if (noPid)
                    return bus.send(m.createErrorReply(login + ".NoSessionForPID", "no session"));
            } else if (method == "GetSession" && args == QVariantList{"c2"}) {
                ++idQueries;
            } else {
                return false;
            }
            return bus.send(m.createReply(QVariant::fromValue(QDBusObjectPath(current))));
        }
        if (m.interface() == properties && m.path() == current && method == "GetAll" &&
            args == QVariantList{session}) {
            QDBusArgument user;
            user.beginStructure();
            user << uid << QDBusObjectPath(root + "/user/test");
            user.endStructure();
            state["User"] = QVariant::fromValue(user);
            if (delay) {
                m.setDelayedReply(true);
                pending = m.createReply(state);
                return true;
            }
            return bus.send(m.createReply(state));
        }
        if (m.interface() == properties && m.path() == root && method == "Get" &&
            args == QVariantList{manager, "PreparingForSleep"})
            return bus.send(m.createReply(QVariant::fromValue(QDBusVariant(sleeping))));
        if (m.path() == path && m.interface() == saver && method == "GetActive") {
            ++saverQueries;
            return bus.send(m.createReply(locked));
        }
        return false;
    }
};
}

class MediaPrivacyTest : public QObject {
    Q_OBJECT
    PrivateBus system, desktop;
    QDBusConnection loginBus{"test-login"}, saverBus{"test-saver"};
    std::unique_ptr<Desktop> service;

    void send(const QString &path, const QString &iface, const QString &name, QVariantList args = {}) {
        auto m = QDBusMessage::createSignal(path, iface, name);
        m.setArguments(args);
        QVERIFY((iface == service->saver ? saverBus : loginBus).send(m));
    }

    void change(const QString &key, QVariant value) {
        service->state.insert(key, value);
        send(current, properties, "PropertiesChanged", {session, QVariantMap{{key, value}}, QStringList{}});
    }

private slots:
    void initTestCase() {
        auto sys = system.startBus(), user = desktop.startBus();
        QVERIFY(sys.startsWith("unix:") && user.startsWith("unix:"));
        qputenv("DBUS_SYSTEM_BUS_ADDRESS", sys);
        qputenv("DBUS_SESSION_BUS_ADDRESS", user);
        loginBus = QDBusConnection::connectToBus(QString::fromUtf8(sys), "test-login");
        saverBus = QDBusConnection::connectToBus(QString::fromUtf8(user), "test-saver");
        QVERIFY(loginBus.registerService(login));
    }

    void init() {
        qputenv("XDG_SESSION_ID", "c2");
        qputenv("XDG_CURRENT_DESKTOP", "KDE");
        qunsetenv("HYPRLAND_INSTANCE_SIGNATURE");
        service = std::make_unique<Desktop>();
        QVERIFY(loginBus.registerVirtualObject("/", service.get(), QDBusConnection::SubPath));
        QVERIFY(saverBus.registerVirtualObject("/", service.get(), QDBusConnection::SubPath));
        QVERIFY(saverBus.registerService(plasma));
    }

    void cleanup() {
        loginBus.unregisterObject("/");
        saverBus.unregisterObject("/");
        saverBus.unregisterService(service->saver);
        service.reset();
    }

    void logindInterruptsAndRechecks() {
        qputenv("XDG_SESSION_ID", "other");
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QVERIFY(!privacy.canShare());
        QTRY_VERIFY_WITH_TIMEOUT(privacy.canShare(), 1000);
        QCOMPARE(service->pidQueries, 1);
        send(current, session, "Lock");
        QTRY_COMPARE(stops.count(), 1);
        QVERIFY(!privacy.canShare());
        change("LockedHint", true);
        change("LockedHint", false);
        QTRY_VERIFY(privacy.canShare());
        QCOMPARE(stops.count(), 1);
        change("Active", false);
        QTRY_COMPARE(stops.count(), 2);
        QVERIFY(!privacy.canShare());
        change("LockedHint", false);
        change("Active", true);
        QTRY_VERIFY(privacy.canShare());
        change("LockedHint", true);
        QTRY_COMPARE(stops.count(), 3);
        QVERIFY(!privacy.canShare());
        change("LockedHint", false);
        QTRY_VERIFY(privacy.canShare());
        service->sleeping = true;
        send(root, manager, "PrepareForSleep", {true});
        QTRY_COMPARE(stops.count(), 4);
        QVERIFY(!privacy.canShare());
        service->sleeping = false;
        send(root, manager, "PrepareForSleep", {false});
        QTRY_VERIFY(privacy.canShare());
        send(root, manager, "SessionRemoved", {"c2", QVariant::fromValue(QDBusObjectPath(current))});
        QTRY_COMPARE(stops.count(), 5);
        QVERIFY(!privacy.canShare());
    }

    void desktopLock_data() {
        QTest::addColumn<QString>("path");
        QTest::newRow("Plasma") << QString("/ScreenSaver");
        QTest::newRow("freedesktop") << QString("/org/freedesktop/ScreenSaver");
        QTest::newRow("GNOME") << QString("/org/gnome/ScreenSaver");
    }

    void desktopLock() {
        QFETCH(QString, path);
        service->path = path;
        if (path.startsWith("/org/gnome/")) {
            qputenv("XDG_CURRENT_DESKTOP", "GNOME");
            QVERIFY(saverBus.unregisterService(plasma));
            service->saver = gnome;
            QVERIFY(saverBus.registerService(gnome));
        }
        const auto name = service->saver;
        service->noPid = true;
        service->locked = true;
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QTRY_VERIFY_WITH_TIMEOUT(service->saverQueries > 0 && service->idQueries > 0, 1000);
        QVERIFY(!privacy.canShare());
        service->locked = false;
        send(service->path, name, "ActiveChanged", {false});
        QTRY_VERIFY(privacy.canShare());
        service->locked = true;
        send(service->path, name, "ActiveChanged", {true});
        QTRY_COMPARE(stops.count(), 1);
        QVERIFY(!privacy.canShare());
        service->locked = false;
        send(service->path, name, "ActiveChanged", {false});
        QTRY_VERIFY(privacy.canShare());
        QVERIFY(saverBus.unregisterService(name));
        QTRY_COMPARE(stops.count(), 2);
        QVERIFY(!privacy.canShare());
    }

    void hypridleRequiresCompositorNotifications() {
        qputenv("XDG_CURRENT_DESKTOP", "Hyprland");
        service->noPid = true;
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QTRY_VERIFY(service->idQueries > 0);
        // A ScreenSaver service can answer GetActive even if Hyprland
        // cannot tell it about a lock. A false reply alone cannot authorize.
        QTRY_VERIFY(privacy.needsNotifier);
        QVERIFY(!privacy.canShare());
        privacy.notifierChanged(7);
        QTRY_VERIFY(privacy.canShare());
        // hypridle answers GetActive at /ScreenSaver and broadcasts through
        // /org/freedesktop/ScreenSaver. LockedHint stays false throughout.
        QCOMPARE(service->path, "/ScreenSaver");
        service->locked = true;
        send("/org/freedesktop/ScreenSaver", plasma, "ActiveChanged", {true});
        QTRY_COMPARE(stops.count(), 1);
        QVERIFY(!privacy.canShare());
        service->locked = false;
        send("/org/freedesktop/ScreenSaver", plasma, "ActiveChanged", {false});
        QTRY_VERIFY(privacy.canShare());
        privacy.notifierChanged(0);
        QCOMPARE(stops.count(), 2);
        QVERIFY(!privacy.canShare());
    }

    void activeCannotClearOtherInterruptions_data() {
        QTest::addColumn<bool>("sleeping");
        QTest::newRow("sleep") << true;
        QTest::newRow("screen") << false;
    }

    void activeCannotClearOtherInterruptions() {
        QFETCH(bool, sleeping);
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QTRY_VERIFY_WITH_TIMEOUT(privacy.canShare(), 1000);
        auto interrupt = [&](bool value) {
            if (sleeping) send(root, manager, "PrepareForSleep", {value});
            else send(service->path, plasma, "ActiveChanged", {value});
        };
        // The lock signal can precede the corresponding property update.
        interrupt(true);
        QTRY_COMPARE(stops.count(), 1);
        change("Active", true);
        change("LockedHint", false);
        QTest::qWait(100);
        QVERIFY(!privacy.canShare());
        interrupt(false);
        QTRY_VERIFY(privacy.canShare());
    }

    void unrelatedChangesDoNotStopSharing() {
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QTRY_VERIFY_WITH_TIMEOUT(privacy.canShare(), 1000);
        send(root + "/session/other", session, "Lock");
        change("IdleHint", true);
        change("Active", true);
        change("LockedHint", false);
        QTest::qWait(100);
        QCOMPARE(stops.count(), 0);
        QVERIFY(privacy.canShare());
    }

    void delayedReplyCannotUndoLock() {
        service->delay = true;
        MediaPrivacy privacy;
        QTRY_COMPARE_WITH_TIMEOUT(service->pending.type(), QDBusMessage::ReplyMessage, 1000);
        send(current, session, "Lock");
        QVERIFY(loginBus.send(service->pending));
        QTest::qWait(100);
        QVERIFY(!privacy.canShare());
        service->delay = false;
        send(current, session, "Unlock");
        QTRY_VERIFY(privacy.canShare());
    }

    void invalidatedProperty() {
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QTRY_VERIFY_WITH_TIMEOUT(privacy.canShare(), 1000);
        service->state.remove("LockedHint");
        send(current, properties, "PropertiesChanged", {session, QVariantMap{}, QStringList{"LockedHint"}});
        QTRY_COMPARE(stops.count(), 1);
        QVERIFY(!privacy.canShare());
    }

    void cannotVerify_data() {
        QTest::addColumn<QString>("condition");
        for (const char *why : {"no locker", "no session", "wrong user", "sleeping", "missing hint", "inactive",
                                "locked", "malformed", "non-graphical", "unresponsive"})
            QTest::newRow(why) << QString::fromUtf8(why);
    }

    void cannotVerify() {
        QFETCH(QString, condition);
        if (condition == "no locker") QVERIFY(saverBus.unregisterService(plasma));
        if (condition == "no session") {
            service->noPid = true;
            qunsetenv("XDG_SESSION_ID");
        }
        if (condition == "wrong user") {
            service->noPid = true;
            ++service->uid;
        }
        if (condition == "sleeping") service->sleeping = true;
        if (condition == "missing hint") service->state.remove("LockedHint");
        if (condition == "inactive") service->state["Active"] = false;
        if (condition == "malformed") service->state["LockedHint"] = 0;
        if (condition == "locked") service->state["LockedHint"] = true;
        if (condition == "non-graphical") service->state["Type"] = "tty";
        if (condition == "unresponsive") service->stall = true;
        QElapsedTimer clock;
        clock.start();
        MediaPrivacy privacy;
        QVERIFY(!privacy.canShare());
        QVERIFY(clock.elapsed() < 250);
        QTRY_VERIFY_WITH_TIMEOUT(service->pidQueries == 1, 1000);
        QTest::qWait(100);
        QVERIFY(!privacy.canShare());
    }

    void lostLogind() {
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QTRY_VERIFY_WITH_TIMEOUT(privacy.canShare(), 1000);
        QVERIFY(loginBus.unregisterService(login));
        QTRY_COMPARE(stops.count(), 1);
        QVERIFY(!privacy.canShare());
        QVERIFY(loginBus.registerService(login));
    }

    void disconnectedBus() {
        MediaPrivacy privacy;
        QSignalSpy stops(&privacy, &MediaPrivacy::interrupted);
        QTRY_VERIFY_WITH_TIMEOUT(privacy.canShare(), 1000);
        desktop.terminate();
        QVERIFY(desktop.waitForFinished(2000));
        QTRY_COMPARE_WITH_TIMEOUT(stops.count(), 1, 2000);
        QVERIFY(!privacy.canShare());
    }
};

QTEST_GUILESS_MAIN(MediaPrivacyTest)
#include "media_privacy_test.moc"
