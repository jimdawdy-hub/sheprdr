#include "tile.h"
#include "session.h"
#include <QDBusConnection>
#include <QNetworkInformation>
#include <QPushButton>
#include <QTcpSocket>
#include <QTimer>

void Tile::watchNetwork() {
    retry = new QTimer(this);
    retry->setSingleShot(true);
    connect(retry, &QTimer::timeout, this, &Tile::checkService);
    connect(cancelRetry, &QPushButton::clicked, this, [this] {
        cancelRecovery();
        showStatus("Disconnected");
    });
    if (!profile.autoReconnect) return;
    auto bus = QDBusConnection::systemBus();
    bus.connect("org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
                "PrepareForSleep", this, SLOT(prepareForSleep(bool)));
    bus.connect("org.freedesktop.NetworkManager", "/org/freedesktop/NetworkManager",
                "org.freedesktop.DBus.Properties", "PropertiesChanged", this,
                SLOT(routeChanged(QString,QVariantMap,QStringList)));
    QNetworkInformation::loadDefaultBackend();
    if (auto info = QNetworkInformation::instance()) {
        connect(info, &QNetworkInformation::reachabilityChanged, this, [this](auto reachability) {
            if (reachability != QNetworkInformation::Reachability::Disconnected) networkChanged();
        });
    }
}

void Tile::routeChanged(const QString &interface, const QVariantMap &updates, const QStringList &) {
    if (interface == "org.freedesktop.NetworkManager" && updates.contains("PrimaryConnection"))
        networkChanged();
}

void Tile::prepareForSleep(bool sleeping) {
    if (asleep == sleeping) return;
    asleep = sleeping;
    networkChanged();
}

void Tile::networkChanged() {
    if (!eligible) return;
    delay = 2;
    retry->stop();
    delete std::exchange(probe, nullptr);
    if (session) {
        // Wait for the current worker to release its transport before restarting.
        restarting = true;
        if (action->isEnabled()) switchSession(false, true);
    } else {
        showStatus(asleep ? "Waiting for wake…" : "Checking connection…");
        cancelRetry->show();
        if (!asleep) retry->start(350);
    }
}

void Tile::cancelRecovery() {
    eligible = restarting = false;
    delay = 2;
    cancelRetry->hide();
    retry->stop();
    delete std::exchange(probe, nullptr);
}

void Tile::sessionEnded(bool networkFailure) {
    if (std::exchange(restarting, false)) networkChanged();
    else if (eligible && networkFailure) scheduleRetry();
    else cancelRecovery();
}

void Tile::scheduleRetry() {
    showStatus(asleep ? "Waiting for wake…" : QString("Retrying in %1s").arg(delay));
    cancelRetry->show();
    if (!asleep) {
        retry->start(delay * 1000);
        delay = qMin(delay * 2, 30);
    }
}

void Tile::checkService() {
    if (!eligible || asleep || session || probe) return;
    probe = new QTcpSocket(this);
    auto finish = [this](bool reachable) {
        auto socket = std::exchange(probe, nullptr);
        socket->disconnect(this);
        socket->abort();
        socket->deleteLater();
        if (reachable) {
            cancelRetry->hide();
            switchSession(false, true);
        } else scheduleRetry();
    };
    connect(probe, &QTcpSocket::connected, this, [finish] { finish(true); });
    connect(probe, &QTcpSocket::errorOccurred, this, [finish] { finish(false); });
    QTimer::singleShot(2500, probe, [this, socket = probe, finish] {
        if (probe == socket) finish(false);
    });
    probe->connectToHost(profile.host, profile.port);
}
