#pragma once
#include "credentials.h"
#include "input.h"
#include "profile.h"
#include <QImage>
#include <QMutex>
#include <QThread>
#include <QWaitCondition>

struct Stream;
struct Picture {
    QImage image;
    QString decoder;
};

// One worker per connection attempt. Only the newest picture crosses to the UI.
class Session final : public QThread {
    Q_OBJECT
public:
    Session(Profile profile, CredentialStore &store, bool replacePassword);
    void cancel();
    void answer(QByteArray value);
    void send(Input event);
    void requireSavedLogin() { automatic = true; }
    bool networkFailure() const { return transient; }
    Picture takeFrame();
signals:
    void prompt(QString message, QString action, bool password);
    void status(QString message);
private:
    void run() override;
    void rdp();
    void sunshine();
    Stream prepareStream();
    void trust(const QByteArray &sha256);
    QByteArray ask(QString message, QString action, bool password = false);
    void publish(QImage image, QString decoder);
    QList<Input> pending(int delayMs);
    bool stopping() const { return stop.stop_requested(); }

    const Profile profile;
    CredentialStore &store;
    const bool replacePassword;
    bool automatic = false;
    bool transient = false;
    std::stop_source stop;
    QMutex mutex;
    QWaitCondition changed;
    QByteArray response;
    Picture latest;
    QList<Input> inputs;
};
