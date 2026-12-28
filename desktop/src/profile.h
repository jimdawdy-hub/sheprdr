#pragma once
#include <QList>
#include <QSize>
#include <QString>

struct Profile {
    QString id, label, host, username;
    quint16 port = 0;
    bool autoReconnect = true;
    QSize size;
    QByteArray pin;
    QString app;
    int fps = 0;
};

QList<Profile> profiles(const QByteArray &toml);
