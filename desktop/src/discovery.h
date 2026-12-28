#pragma once
#include "profile.h"

class QThread;
void startDiscovery(QThread *worker);
QList<Profile> announcements(const QByteArray &data);
QList<Profile> scanDesktops();
QString testDesktop(const QString &host, quint16 port, bool sunshine);
