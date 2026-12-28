#pragma once
#include <QList>
#include <QSize>
#include <QString>

struct Profile {
    QString id, label, host, username;
    quint16 port = 0;
    QSize size;
    QByteArray pin;
    QString app;
    int fps = 0;
    QString clipboardMode = "focused";
    int maxBytes = 1 << 20;
    QString sshTarget, clipboardSession, sessionType;
    QString uploadDirectory = "~/Downloads", wakeMac;
    bool telemetry = false;
};

QList<Profile> profiles(const QByteArray &toml);
