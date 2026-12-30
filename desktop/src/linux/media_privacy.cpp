#include "media_privacy.h"
#include "lock-notify.h"

#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingReply>
#include <QDBusServiceWatcher>
#include <QGuiApplication>
#include <wayland-client.h>
#include <unistd.h>
#include <utility>

namespace {
const QString login = "org.freedesktop.login1";
const QString root = "/org/freedesktop/login1";
const QString manager = login + ".Manager";
const QString session = login + ".Session";
const QString properties = "org.freedesktop.DBus.Properties";
const QStringList watched{"Active", "LockedHint", "State", "Type"};

void query(QObject *owner, const QDBusConnection &bus, const QString &service, const QString &path,
           const QString &interface, const QString &method, const QVariantList &args, auto callback) {
    auto message = QDBusMessage::createMethodCall(service, path, interface, method);
    message.setAutoStartService(false);
    message.setArguments(args);
    auto *call = new QDBusPendingCallWatcher(bus.asyncCall(message, 1000), owner);
    QObject::connect(call, &QDBusPendingCallWatcher::finished, owner, [call, callback] {
        call->deleteLater();
        callback(*call);
    });
}

bool isBool(const QVariant &value, bool expected) {
    return value.typeId() == QMetaType::Bool && value.toBool() == expected;
}

bool allowsSharing(const QString &key, const QVariant &value) {
    if (key == "Type") return value == "wayland" || value == "x11";
    if (key == "State") return value == "active";
    return isBool(value, key == "Active");
}

bool unlocked(const QVariantMap &state) {
    for (const auto &key : watched)
        if (!allowsSharing(key, state.value(key))) return false;
    const auto user = state.value("User").value<QDBusArgument>();
    return user.currentSignature() == "(uo)" &&
           qdbus_cast<std::pair<uint, QDBusObjectPath>>(user).first == getuid();
}
}

MediaPrivacy::MediaPrivacy(QObject *parent) : QObject(parent) {
    const auto system = QDBusConnection::systemBus();
    if (!system.isConnected()) return;
    if (auto *app = qobject_cast<QGuiApplication *>(QCoreApplication::instance())) {
        if (auto *wayland = app->nativeInterface<QNativeInterface::QWaylandApplication>())
            display = wayland->display();
    }
    query(this, system, login, root, manager, "GetSessionByPID",
          {uint(QCoreApplication::applicationPid())}, [this, system](QDBusPendingReply<QDBusObjectPath> reply) {
        if (reply.isValid()) {
            observe(reply.value().path());
            return;
        }
        // Apps launched by the user service manager can be outside a session scope.
        const auto id = qEnvironmentVariable("XDG_SESSION_ID");
        if (reply.error().name() != login + ".NoSessionForPID" ||
            id.isEmpty() || id == "auto" || id == "self") return;
        query(this, system, login, root, manager, "GetSession", {id},
              [this](QDBusPendingReply<QDBusObjectPath> result) {
            if (result.isValid()) observe(result.value().path());
        });
    });
}

MediaPrivacy::~MediaPrivacy() {
    if (initial) wl_callback_destroy(initial);
    if (notification) hyprland_lock_notification_v1_destroy(notification);
    if (registry) wl_registry_destroy(registry);
}

void MediaPrivacy::watchHyprland() {
    if (!display) return;
    static const wl_registry_listener listener = {
        [](void *data, wl_registry *, uint32_t name, const char *interface, uint32_t) {
            if (!qstrcmp(interface, hyprland_lock_notifier_v1_interface.name))
                static_cast<MediaPrivacy *>(data)->subscribe(name);
        },
        [](void *data, wl_registry *, uint32_t name) {
            auto *self = static_cast<MediaPrivacy *>(data);
            if (name == self->notifier) self->lost();
        }
    };
    registry = wl_display_get_registry(display);
    if (!registry || wl_registry_add_listener(registry, &listener, this) < 0) lost();
}

void MediaPrivacy::subscribe(uint32_t name) {
    if (failed || notifier) return;
    notifier = name;
    auto *provider = static_cast<hyprland_lock_notifier_v1 *>(
        wl_registry_bind(registry, name, &hyprland_lock_notifier_v1_interface, 1));
    if (!provider) return lost();
    notification = hyprland_lock_notifier_v1_get_lock_notification(provider);
    hyprland_lock_notifier_v1_destroy(provider);
    static const hyprland_lock_notification_v1_listener events = {
        [](void *data, auto *) { static_cast<MediaPrivacy *>(data)->screen(true); },
        [](void *data, auto *) { static_cast<MediaPrivacy *>(data)->screen(false); }
    };
    if (!notification || hyprland_lock_notification_v1_add_listener(notification, &events, this) < 0)
        return lost();

    // A locked compositor sends "locked" immediately. Wait for all events up
    // to this request before treating silence as unlocked, without blocking Qt.
    static const wl_callback_listener synced = {
        [](void *data, wl_callback *callback, uint32_t) {
            auto *self = static_cast<MediaPrivacy *>(data);
            wl_callback_destroy(callback);
            self->initial = nullptr;
            self->verify();
        }
    };
    initial = wl_display_sync(display);
    if (!initial || wl_callback_add_listener(initial, &synced, this) < 0) lost();
}

void MediaPrivacy::observe(const QString &path) {
    sessionPath = path;
    const auto environment = qEnvironmentVariable("XDG_CURRENT_DESKTOP").toUpper();
    const auto primary = environment.section(':', 0, 0);
    needsNotifier = primary == "HYPRLAND" ||
                    !qEnvironmentVariableIsEmpty("HYPRLAND_INSTANCE_SIGNATURE");
    auto system = QDBusConnection::systemBus();
    auto watch = [this](QDBusConnection &bus, const QString &service) {
        auto *watcher = new QDBusServiceWatcher(service, bus, QDBusServiceWatcher::WatchForOwnerChange, this);
        connect(watcher, &QDBusServiceWatcher::serviceOwnerChanged, this, &MediaPrivacy::lost);
        return bus.connect({}, "/org/freedesktop/DBus/Local", "org.freedesktop.DBus.Local",
                           "Disconnected", this, SLOT(lost()));
    };
    if (!watch(system, login) ||
        !system.connect(login, root, manager, "PrepareForSleep", this, SLOT(sleep(bool))) ||
        !system.connect(login, root, manager, "PrepareForShutdown", this, SLOT(sleep(bool))) ||
        !system.connect(login, root, manager, "SessionRemoved", this, SLOT(removed(QString,QDBusObjectPath))) ||
        !system.connect(login, path, session, "Lock", this, SLOT(lock())) ||
        !system.connect(login, path, session, "Unlock", this, SLOT(unlock())) ||
        !system.connect(login, path, properties, "PropertiesChanged", this,
                        SLOT(changed(QString,QVariantMap,QStringList)))) return lost();
    if (needsNotifier) return watchHyprland();

    // Standalone idle daemons can answer GetActive=false even when they
    // have no way to observe the screen lock. Only use desktop lock services.
    const bool gnome = primary == "GNOME" || environment == "UBUNTU:GNOME" ||
                       environment == "GNOME-CLASSIC:GNOME";
    if (!gnome && primary != "KDE") return lost();
    saver = gnome ? "org.gnome.ScreenSaver" : "org.freedesktop.ScreenSaver";
    saverPath = gnome ? "/org/gnome/ScreenSaver" : "/ScreenSaver";
    auto desktop = QDBusConnection::sessionBus();
    if (!desktop.isConnected() || !watch(desktop, saver) ||
        !desktop.connect(saver, {}, saver, "ActiveChanged", this, SLOT(screen(bool)))) return lost();
    verify();
}

void MediaPrivacy::verify() {
    if (failed || lockRequested || asleep || screenLocked || ready) return;
    if (needsNotifier && (!notification || initial)) return;
    const auto system = QDBusConnection::systemBus();
    confirmed = 0;
    const auto attempt = ++generation;
    auto confirm = [this, attempt](bool valid) {
        if (generation == attempt && valid && ++confirmed == (needsNotifier ? 2 : 3)) ready = true;
    };
    query(this, system, login, sessionPath, properties, "GetAll", {session},
          [confirm](QDBusPendingReply<QVariantMap> reply) {
        confirm(reply.isValid() && unlocked(reply.value()));
    });
    query(this, system, login, root, properties, "Get", {manager, "PreparingForSleep"},
          [confirm](QDBusPendingReply<QVariant> reply) {
        confirm(reply.isValid() && isBool(reply.value(), false));
    });
    if (needsNotifier) return;
    query(this, QDBusConnection::sessionBus(), saver, saverPath, saver, "GetActive", {},
          [this, attempt, confirm](QDBusPendingReply<bool> reply) {
        if (attempt != generation) return;
        const auto error = reply.error().type();
        if (saverPath == "/ScreenSaver" && (error == QDBusError::UnknownObject ||
            error == QDBusError::UnknownInterface || error == QDBusError::UnknownMethod)) {
            saverPath = "/org/freedesktop/ScreenSaver";
            verify();
            return;
        }
        if (reply.isValid() && reply.value()) return screen(true);
        confirm(reply.isValid());
    });
}

void MediaPrivacy::revoke() {
    ++generation; // Discard late replies to queries started before the interruption.
    if (std::exchange(ready, false)) emit interrupted();
}

void MediaPrivacy::lost() {
    failed = true;
    revoke();
}

void MediaPrivacy::lock() {
    lockRequested = true;
    revoke();
}

void MediaPrivacy::unlock() {
    lockRequested = false;
    verify();
}

void MediaPrivacy::sleep(bool starting) {
    asleep = starting;
    if (starting) revoke();
    else verify();
}

void MediaPrivacy::screen(bool active) {
    const bool wasLocked = std::exchange(screenLocked, active);
    if (active) revoke();
    else if (wasLocked) unlock();
    else verify();
}

void MediaPrivacy::removed(const QString &, const QDBusObjectPath &path) {
    if (sessionPath == path.path()) lost();
}

void MediaPrivacy::changed(const QString &interface, const QVariantMap &values, const QStringList &invalidated) {
    if (interface != session) return;
    const auto hint = values.value("LockedHint");
    if (hint.typeId() == QMetaType::Bool) {
        if (hintLocked && !hint.toBool()) lockRequested = false;
        hintLocked = hint.toBool();
    }
    bool recheck = false;
    for (const auto &key : watched) {
        if (invalidated.contains(key)) {
            revoke();
            verify();
            return;
        }
        if (!values.contains(key)) continue;
        if (!allowsSharing(key, values.value(key))) {
            revoke();
            return;
        }
        recheck = true;
    }
    if (recheck) verify();
}
