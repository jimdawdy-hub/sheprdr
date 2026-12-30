#include "media_privacy.h"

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
    if (!system.isConnected() || !QDBusConnection::sessionBus().isConnected()) return;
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
    if (registry) wl_registry_destroy(registry);
}

void MediaPrivacy::notifierChanged(uint32_t name) {
    notifier = name;
    if (name) verify();
    else lost();
}

void MediaPrivacy::observe(const QString &path) {
    sessionPath = path;
    const auto environment = qEnvironmentVariable("XDG_CURRENT_DESKTOP");
    const auto gnome = environment.contains("GNOME", Qt::CaseInsensitive);
    needsNotifier = environment.contains("Hyprland", Qt::CaseInsensitive) ||
                    !qEnvironmentVariableIsEmpty("HYPRLAND_INSTANCE_SIGNATURE");
    if (needsNotifier) {
        // hypridle exports GetActive even without the compositor events that
        // update it. Require the underlying protocol on the app's own display.
        static const wl_registry_listener listener = {
            [](void *data, wl_registry *, uint32_t name, const char *interface, uint32_t) {
                if (!qstrcmp(interface, "hyprland_lock_notifier_v1"))
                    static_cast<MediaPrivacy *>(data)->notifierChanged(name);
            },
            [](void *data, wl_registry *, uint32_t name) {
                auto self = static_cast<MediaPrivacy *>(data);
                if (name == self->notifier) self->notifierChanged(0);
            }
        };
        auto app = qobject_cast<QGuiApplication *>(QCoreApplication::instance());
        auto wayland = app ? app->nativeInterface<QNativeInterface::QWaylandApplication>() : nullptr;
        if (wayland) registry = wl_display_get_registry(wayland->display());
        if (registry) wl_registry_add_listener(registry, &listener, this);
    }
    saver = gnome ? "org.gnome.ScreenSaver" : "org.freedesktop.ScreenSaver";
    saverPath = gnome ? "/org/gnome/ScreenSaver" : "/ScreenSaver";
    auto system = QDBusConnection::systemBus();
    auto desktop = QDBusConnection::sessionBus();
    auto watch = [this](QDBusConnection &bus, const QString &service) {
        auto *watcher = new QDBusServiceWatcher(service, bus, QDBusServiceWatcher::WatchForOwnerChange, this);
        connect(watcher, &QDBusServiceWatcher::serviceOwnerChanged, this, &MediaPrivacy::lost);
        return bus.connect({}, "/org/freedesktop/DBus/Local", "org.freedesktop.DBus.Local",
                           "Disconnected", this, SLOT(lost()));
    };
    if (!watch(system, login) || !watch(desktop, saver) ||
        !system.connect(login, root, manager, "PrepareForSleep", this, SLOT(sleep(bool))) ||
        !system.connect(login, root, manager, "PrepareForShutdown", this, SLOT(sleep(bool))) ||
        !system.connect(login, root, manager, "SessionRemoved", this, SLOT(removed(QString,QDBusObjectPath))) ||
        !system.connect(login, path, session, "Lock", this, SLOT(lock())) ||
        !system.connect(login, path, session, "Unlock", this, SLOT(unlock())) ||
        !system.connect(login, path, properties, "PropertiesChanged", this,
                        SLOT(changed(QString,QVariantMap,QStringList))) ||
        !desktop.connect(saver, {}, saver, "ActiveChanged", this, SLOT(screen(bool)))) {
        lost();
        return;
    }
    verify();
}

void MediaPrivacy::verify() {
    if (failed || lockRequested || asleep || screenLocked || ready || (needsNotifier && !notifier)) return;
    const auto system = QDBusConnection::systemBus();
    confirmed = 0;
    const auto attempt = ++generation;
    auto confirm = [this, attempt](bool valid) {
        if (generation == attempt && valid && ++confirmed == 3) ready = true;
    };
    query(this, system, login, sessionPath, properties, "GetAll", {session},
          [confirm](QDBusPendingReply<QVariantMap> reply) {
        confirm(reply.isValid() && unlocked(reply.value()));
    });
    query(this, system, login, root, properties, "Get", {manager, "PreparingForSleep"},
          [confirm](QDBusPendingReply<QVariant> reply) {
        confirm(reply.isValid() && isBool(reply.value(), false));
    });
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
        confirm(reply.isValid() && !reply.value());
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
    screenLocked = active;
    if (active) revoke();
    else verify();
}

void MediaPrivacy::removed(const QString &, const QDBusObjectPath &path) {
    if (sessionPath == path.path()) lost();
}

void MediaPrivacy::changed(const QString &interface, const QVariantMap &values, const QStringList &invalidated) {
    if (interface != session) return;
    if (isBool(values.value("LockedHint"), false)) lockRequested = false;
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
