#pragma once
#include "profile.h"
#include "credentials.h"
#include "watchdog.h"
#include <QElapsedTimer>
#include <QWidget>

class Session;
class QBoxLayout;
class QMenu;
class QLabel;
class QLineEdit;
class QToolButton;
class QPushButton;
class QSystemTrayIcon;
class Screen;
class Clipboard;

class Tile final : public QWidget {
    Q_OBJECT
public:
    Tile(Profile profile, CredentialStore &store);
    ~Tile() override;
    quint64 presentedFrames() const;
signals:
    void routingChanged(bool selected, bool shortcuts);
private:
    friend class Screen;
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
