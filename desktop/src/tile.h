#pragma once
#include "profile.h"
#include "credentials.h"
#include <QWidget>

class Session;
class QLabel;
class QLineEdit;
class QToolButton;
class QPushButton;
class Screen;
class Clipboard;

class Tile final : public QWidget {
    Q_OBJECT
public:
    Tile(Profile profile, CredentialStore &store);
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
private:
    friend class Screen;
    void paste(bool terminal);
    void closeClipboard();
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
    QToolButton *listen;
    QPushButton *action;
    QPushButton *accept;
    QPushButton *newPassword;
    QWidget *notice;
};
