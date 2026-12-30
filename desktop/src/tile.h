#pragma once
#include "profile.h"
#include "credentials.h"
#include "watchdog.h"
#include <QElapsedTimer>
#include <QPointer>
#include <QWidget>

class Session;
class MediaSharing;
class QBoxLayout;
class QMenu;
class QLabel;
class QLineEdit;
class QToolButton;
class QPushButton;
class QSystemTrayIcon;
class Screen;
class Clipboard;
class Broadcast;
struct Input;

class Tile final : public QWidget {
    Q_OBJECT
    Q_PROPERTY(bool autoReconnect READ autoReconnect CONSTANT)
    bool autoReconnect() const { return profile.autoReconnect; }
public:
    Tile(Profile profile, CredentialStore &store, MediaSharing *sharing = nullptr);
    const QString &profileId() const { return profile.id; }
    ~Tile() override;
    const Profile &configuration() const { return profile; }
    bool connecting() const { return session != nullptr; }
    bool ready() const;
    void focusDesktop();
    QImage frame() const;
    quint64 presentedFrames() const;
signals:
    void stateChanged();
    void routingChanged(bool selected, bool shortcuts);
    void editProfile(const QString &id);
private:
    friend class Screen;
    friend class Broadcast;
    friend class MediaSharing;
    QPointer<MediaSharing> sharing;
    Broadcast *broadcast = nullptr;
    bool recipient = false;
    QWidget *picture() const;
    void setBroadcast(Broadcast *group, bool selected);
    void keyInput(const Input &event);
    void pasteHere(bool terminal);
    void paste(bool terminal);
    void openClipboard();
    void closeClipboard();
    Q_SIGNAL void updateFrame();
    void copyScreenshot();
    QMenu *menu;
    QAction *screenshot;
    QAction *viewOnly;
    QLabel *feedback;
    QTimer *clearFeedback;
    void setupWatch(QBoxLayout *footer);
    void resetPresentation();
    void updateActivity();
    void clearAlert();
    DesktopWatchdog watchdog;
    QElapsedTimer clock;
    QTimer *watchTimer;
    QMenu *watchMenu;
    QAction *watchOff;
    QLabel *activity;
    QToolButton *alert;
    QSystemTrayIcon *notification = nullptr;
    Clipboard *clipboard = nullptr;
    QPushButton *copy;
    void toggle(bool replacePassword = false);
    void switchSession(bool replacePassword, bool retrying);
    friend class RecoveryTest;
    void watchNetwork();
    void cancelRecovery();
    void scheduleRetry();
    void checkService();
    void sessionEnded(bool networkFailure);
    Q_SLOT void prepareForSleep(bool sleeping);
    Q_SLOT void networkChanged();
    Q_SLOT void routeChanged(const QString &interface, const QVariantMap &updates,
                             const QStringList &invalidated);
    bool eligible = false, asleep = false, restarting = false;
    int delay = 2;
    QTimer *retry;
    QPushButton *cancelRetry;
    class QTcpSocket *probe = nullptr;
    void showStatus(QString text);
    const Profile profile;
    CredentialStore &store;
    Session *session = nullptr;
    Screen *screen;
    QLabel *message;
    QLabel *state;
    QLineEdit *secret;
    QToolButton *listen;
    QPushButton *action;
    QPushButton *accept;
    QPushButton *newPassword;
    QWidget *notice;
    QPushButton *doctor;
    void diagnose();
};
