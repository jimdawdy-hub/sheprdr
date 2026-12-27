#pragma once
#include <QByteArray>
#include <QString>

struct ServerInfo {
    QByteArray id, appVersion, gfeVersion;
    quint16 port = 0;
    quint32 codecs = 0;
    bool paired = false, busy = false;
    int active = 0;
    QByteArray action(int app, const QByteArray &expectedId) const;
};

ServerInfo serverInfo(const QByteArray &data);
int applicationId(const QByteArray &data, const QString &name);
QByteArray streamUrl(const QString &input, const QString &host);

struct Stream {
    ServerInfo server;
    QByteArray url, key, iv;
};
