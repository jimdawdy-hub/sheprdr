#pragma once
#include "profile.h"

QList<Profile> announcements(const QByteArray &data);
QList<Profile> scanDesktops();
QString testDesktop(const QString &host, quint16 port, bool sunshine);
