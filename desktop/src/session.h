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
#include <sheprdr_media.h>

struct InputChannels {
    std::shared_ptr<SheprdrMedia> controller;
    bool microphone = false;
    bool camera = false;
};

using MediaSession = std::shared_ptr<SheprdrMediaSession>;

struct Stream;
struct SheprdrRDPSession;
struct Picture {
    QImage image;
    QString decoder;
};

// One worker per connection attempt. Only the newest picture crosses to the UI.
class Session final : public QThread {
    Q_OBJECT
public:
    Session(Profile profile, CredentialStore &store, bool replacePassword, InputChannels channels = {});
    MediaSession mediaSession(SheprdrMediaKind kind);
    void setAudio(bool enabled);
    void cancel();
    void answer(QByteArray value);
    void send(Input event);
    void requireSavedLogin() { automatic = true; }
    bool networkFailure() const { return transient; }
    Picture takeFrame();
    // The worker retains ownership. Only use the handle inside this callback.
    template<typename F> void withRdp(F operation) {
        QMutexLocker lock(&rdpLock);
        if (rdpHandle && !stopping()) operation(rdpHandle);
    }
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
    const InputChannels channels;
    bool automatic = false;
    bool transient = false;
    std::stop_source stop;
    QMutex mutex, rdpLock;
    SheprdrRDPSession *rdpHandle = nullptr;
    MediaSession media;
    QWaitCondition changed;
    QByteArray response;
    DesktopAudio audio;
    std::atomic_bool listening = false;
    Picture latest;
    QList<Input> inputs;
};
