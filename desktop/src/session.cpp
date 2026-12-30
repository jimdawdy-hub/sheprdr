#include "session.h"

Session::Session(Profile p, CredentialStore &credentials, bool replace, InputChannels inputs)
    : profile(std::move(p)), store(credentials), replacePassword(replace), channels(std::move(inputs)) {}

MediaSession Session::mediaSession(SheprdrMediaKind kind) {
    QMutexLocker lock(&rdpLock);
    if (stopping() || !(kind == SHEPRDR_CAMERA ? channels.camera : channels.microphone)) return {};
    return media;
}

void Session::setAudio(bool enabled) {
    if (listening.exchange(enabled) != enabled) audio.setEnabled(enabled);
}

void Session::cancel() {
    setAudio(false);
    stop.request_stop();
    {
        QMutexLocker lock(&rdpLock);
        sheprdr_media_disconnect(media.get());
    }
    QMutexLocker lock(&mutex);
    changed.wakeAll();
}

void Session::answer(QByteArray value) {
    QMutexLocker lock(&mutex);
    response = std::move(value);
    changed.wakeAll();
}

QByteArray Session::ask(QString message, QString action, bool password) {
    if (automatic) throw QString("Manual approval or sign-in required. Click Reconnect.");
    emit prompt(message, action, password);
    QMutexLocker lock(&mutex);
    while (!stopping() && response.isNull()) changed.wait(&mutex);
    if (stopping()) throw QString("Disconnected");
    return std::exchange(response, {});
}

void Session::trust(const QByteArray &sha256) {
    QString text = "Verify the SHA-256 fingerprint for " + profile.host;
    for (int i = 0; i < sha256.size(); i += 8)
        text += "\n" + sha256.mid(i, 8).toHex(':');
    ask(text, "Trust certificate");
}

void Session::publish(QImage image, QString decoder) {
    QMutexLocker lock(&mutex);
    latest = {std::move(image), std::move(decoder)};
}

Picture Session::takeFrame() {
    QMutexLocker lock(&mutex);
    return std::exchange(latest, {});
}

void Session::send(Input event) {
    QMutexLocker lock(&mutex);
    if (stopping()) return;
    if (event.kind == Input::Move && !inputs.empty() && inputs.last().kind == Input::Move)
        inputs.last() = event;
    else if (inputs.size() < 512)
        inputs.append(event);
    else
        stop.request_stop();
    changed.wakeOne();
}

QList<Input> Session::pending(int delayMs) {
    QMutexLocker lock(&mutex);
    if (inputs.empty() && !stopping()) changed.wait(&mutex, delayMs);
    if (stopping()) {
        inputs.removeIf([](const Input &input) {
            return input.down || (input.kind != Input::Key && input.kind != Input::Button);
        });
    }
    return std::exchange(inputs, {});
}

void Session::run() {
    try {
        if (profile.app.isEmpty()) rdp();
        else sunshine();
    } catch (const QString &error) {
        if (!stopping()) {
            emit status(error);
            return;
        }
    }
    emit status("Disconnected");
}
