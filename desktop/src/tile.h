#pragma once
#include "profile.h"
#include "credentials.h"
#include <QWidget>

class Session;
class QLabel;
class QLineEdit;
class QPushButton;
class Screen;
class Clipboard;
class Broadcast;
struct Input;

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
    friend class Broadcast;
    Broadcast *broadcast = nullptr;
    bool recipient = false;
    QWidget *picture() const;
    void setBroadcast(Broadcast *group, bool selected);
    void keyInput(const Input &event);
    void pasteHere(bool terminal);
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
    QPushButton *action;
    QPushButton *accept;
    QPushButton *newPassword;
    QWidget *notice;
};
