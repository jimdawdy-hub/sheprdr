#pragma once

#include <QObject>
#include <QVariantMap>

class QDBusObjectPath;
struct wl_display;
struct wl_registry;
struct wl_callback;
struct hyprland_lock_notification_v1;

class MediaPrivacy : public QObject {
    Q_OBJECT
public:
    explicit MediaPrivacy(QObject *parent = nullptr);
    ~MediaPrivacy() override;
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
    friend class MediaPrivacyTest;
    void watchHyprland();
    void subscribe(uint32_t name);
    void observe(const QString &path);
    void verify();
    void revoke();

    QString sessionPath, saver, saverPath;
    wl_display *display = nullptr;
    wl_registry *registry = nullptr;
    hyprland_lock_notification_v1 *notification = nullptr;
    wl_callback *initial = nullptr;
    bool needsNotifier = false;
    uint32_t notifier = 0;
    bool ready = false, failed = false;
    bool lockRequested = false, asleep = false, screenLocked = false, hintLocked = false;
    unsigned generation = 0;
    int confirmed = 0;
};
