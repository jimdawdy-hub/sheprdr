#pragma once
#include "credentials.h"
#include "audio.h"
#include <atomic>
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
    void setAudio(bool enabled);
    void cancel();
    void answer(QByteArray value);
    void send(Input event);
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
    std::stop_source stop;
    QMutex mutex;
    QWaitCondition changed;
    QByteArray response;
    DesktopAudio audio;
    std::atomic_bool listening = false;
    Picture latest;
    QList<Input> inputs;
};
