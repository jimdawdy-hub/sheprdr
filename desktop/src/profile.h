#pragma once
#include "shortcuts.h"
#include <QList>
#include <QSize>
#include <QString>

struct Profile {
    QString id, label, host, username;
    quint16 port = 0;
    QSize size;
    QByteArray pin;
    QKeyCombination releaseKey = localKeyboardShortcut;
    QString app;
    int fps = 0;
};

QList<Profile> profiles(const QByteArray &toml, bool allowEmpty = false);
