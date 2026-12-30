#pragma once

#include <QObject>
#include <QVariantMap>

class QDBusObjectPath;

class MediaPrivacy : public QObject {
    Q_OBJECT
public:
    explicit MediaPrivacy(QObject *parent = nullptr);
    bool canShare() const { return ready; }

signals:
    void interrupted();

private slots:
    void lost();
    void lock();
    void unlock();
    void sleep(bool starting);
    void screen(bool active);
    void removed(const QString &id, const QDBusObjectPath &path);
    void changed(const QString &interface, const QVariantMap &values, const QStringList &invalidated);

private:
    void observe(const QString &path);
    void verify();
    void revoke();

    QString sessionPath, saver, saverPath;
    bool ready = false, failed = false;
    bool lockRequested = false, asleep = false, screenLocked = false;
    unsigned generation = 0;
    int confirmed = 0;
};
