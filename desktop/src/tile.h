#pragma once
#include "profile.h"
#include "credentials.h"
#include <QWidget>

class Session;
class QLabel;
class QLineEdit;
class QPushButton;
class Screen;

class Tile final : public QWidget {
    Q_OBJECT
    Q_PROPERTY(bool autoReconnect READ autoReconnect CONSTANT)
    bool autoReconnect() const { return profile.autoReconnect; }
public:
    Tile(Profile profile, CredentialStore &store);
    ~Tile() override;
    quint64 presentedFrames() const;
signals:
    void routingChanged(bool selected, bool shortcuts);
private:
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
    QPushButton *action;
    QPushButton *accept;
    QPushButton *newPassword;
    QWidget *notice;
};
