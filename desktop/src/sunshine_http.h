#pragma once
#include <QSslCertificate>
#include <QSslKey>
#include <stop_token>

struct Pairing {
    QByteArray clientId, bundle, password, serverId, certificate;
    quint16 port = 0;
    QSslCertificate client;
    QSslKey key;
    void loadClient();
    QByteArray encode() const;
    static Pairing decode(const QByteArray &data);
};

struct SunshineHttp {
    QString host;
    quint16 port;
    const Pairing &pairing;
    std::stop_token stop;
    bool tls;

    QByteArray get(QByteArray endpoint, QByteArray arguments = {}, int seconds = 5) const;
};
