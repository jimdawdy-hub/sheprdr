#include "sunshine_http.h"
#include <QBuffer>
#include <QDataStream>
#include <QEventLoop>
#include <QNetworkAccessManager>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QSslConfiguration>
#include <QTimer>
#include <QUuid>

void Pairing::loadClient() {
    QBuffer buffer(&bundle);
    if (!buffer.open(QIODevice::ReadOnly) ||
        !QSslCertificate::importPkcs12(&buffer, &key, &client, nullptr, password))
        throw QString("Cannot load the Sunshine client identity.");
}

QByteArray Pairing::encode() const {
    QByteArray data;
    QDataStream out(&data, QIODevice::WriteOnly);
    out.setVersion(QDataStream::Qt_6_0);
    out << clientId << bundle << password << serverId << certificate << port;
    return data;
}

Pairing Pairing::decode(const QByteArray &data) {
    Pairing p;
    QDataStream in(data);
    in.setVersion(QDataStream::Qt_6_0);
    in >> p.clientId >> p.bundle >> p.password >> p.serverId >> p.certificate >> p.port;
    if (in.status() != QDataStream::Ok || !in.atEnd() || !p.port || p.clientId.size() != 16 ||
        p.serverId.isEmpty() || QSslCertificate(p.certificate, QSsl::Der).isNull())
        throw QString("Invalid Sunshine pairing in the keyring.");
    p.loadClient();
    return p;
}

QByteArray SunshineHttp::get(QByteArray endpoint, QByteArray arguments, int seconds) const {
    if (stop.stop_requested()) throw QString("Disconnected");
    QUrl url;
    url.setScheme(tls ? "https" : "http");
    url.setHost(host);
    url.setPort(port);
    url.setPath("/" + endpoint);
    url.setQuery("uniqueid=" + pairing.clientId + "&uuid=" +
                 QUuid::createUuid().toByteArray(QUuid::WithoutBraces) + arguments);
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setRawHeader("Accept-Encoding", "identity");
    if (tls) {
        auto config = request.sslConfiguration();
        config.setLocalCertificate(pairing.client);
        config.setPrivateKey(pairing.key);
        request.setSslConfiguration(config);
    }

    // Fresh connections give every request its own pre-send certificate check.
    QNetworkAccessManager manager;
    manager.setProxy(QNetworkProxy::NoProxy);
    QEventLoop loop;
    auto reply = manager.get(request);
    bool verified = !tls, changed = false;
    auto verify = [&] {
        const auto leaf = reply->sslConfiguration().peerCertificate();
        verified = tls && !leaf.isNull() && leaf.toDer() == pairing.certificate;
        if (!verified) {
            changed = true;
            reply->abort();
        }
    };
    QObject::connect(reply, &QNetworkReply::encrypted, &loop, verify);
    QObject::connect(reply, &QNetworkReply::sslErrors, &loop, [&](const QList<QSslError> &errors) {
        verify();
        if (verified) reply->ignoreSslErrors(errors);
    });
    constexpr int limit = 256 * 1024;
    reply->setReadBufferSize(limit + 1);
    QObject::connect(reply, &QNetworkReply::readyRead, &loop, [&] {
        if (reply->bytesAvailable() > limit) reply->abort();
    });
    QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
    QTimer::singleShot(seconds * 1000, reply, &QNetworkReply::abort);
    std::stop_callback cancel(stop, [reply] {
        QMetaObject::invokeMethod(reply, &QNetworkReply::abort, Qt::QueuedConnection);
    });
    if (!reply->isFinished()) loop.exec();
    if (changed) throw QString("Sunshine certificate changed. Connection blocked.");
    if (!verified || reply->error() != QNetworkReply::NoError ||
        reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt() != 200 ||
        reply->bytesAvailable() > limit)
        throw QString("Could not complete the Sunshine request. Check the server and pairing.");
    return reply->readAll();
}
