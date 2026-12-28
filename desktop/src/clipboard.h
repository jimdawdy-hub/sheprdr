#pragma once
#include "profile.h"
#include <QObject>
#include <QPointer>

class Session;
class QPushButton;
class QMimeData;

// Lives on the GUI thread, for exactly one connected tile.
class Clipboard : public QObject {
public:
    enum Action { Copy, Paste, Terminal };
    Clipboard(const Profile &p, Session &s, QPushButton &button);
    virtual void focus(bool active) { selected = active; }
    virtual void broadcast(bool active, bool recipient) = 0;
    virtual void send(Action action) = 0;
    static Clipboard *sunshine(const Profile &, Session &, QPushButton &);
    static Clipboard *rdp(const Profile &, Session &, QPushButton &);
protected:
    const Profile &profile;
    Session &session;
    QPushButton &button;
    bool selected = false, paused = false;

    bool repeatedSelection();
    bool automatic() const;
    bool receives() const;
    void status(const QString &text, bool enabled = true);
    static bool allowed(const QMimeData *mime, bool explicitCopy, bool webImage = false);
    QString plain(const QMimeData *mime) const;
private:
    QPointer<const QMimeData> lastSelection;
};
