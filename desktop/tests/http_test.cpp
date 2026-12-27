#include "fakes.h"
#include "sunshine_http.h"
#include <QSslServer>
#include <QSslSocket>
#include <QTest>

class HttpTest : public QObject {
    Q_OBJECT
private slots:
    void onlySendsToPinnedLeaf() {
        TestIdentity first, second;
        QSslServer listener;
        auto config = listener.sslConfiguration();
        config.setLocalCertificate(first.cert);
        config.setPrivateKey(first.key);
        config.setPeerVerifyMode(QSslSocket::VerifyNone);
        listener.setSslConfiguration(config);
        QVERIFY(listener.listen(QHostAddress::LocalHost));
        int received = 0;
        connect(&listener, &QTcpServer::pendingConnectionAvailable, this, [&] {
            auto client = listener.nextPendingConnection();
            connect(client, &QIODevice::readyRead, client, [&, client] {
                if (client->readAll().startsWith("GET /serverinfo?")) ++received;
                client->write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
                client->disconnectFromHost();
            });
        });
        Pairing p;
        p.certificate = first.cert.toDer();
        p.client = second.cert;
        p.key = second.key;
        SunshineHttp http{"127.0.0.1", listener.serverPort(), p, {}, true};
        QCOMPARE(http.get("serverinfo"), "ok");
        QCOMPARE(received, 1);
        config.setLocalCertificate(second.cert);
        config.setPrivateKey(second.key);
        listener.setSslConfiguration(config);
        try {
            http.get("serverinfo");
            QFAIL("Changed certificate accepted");
        } catch (const QString &reason) {
            QVERIFY(reason.contains("changed"));
        }
        QCOMPARE(received, 1);
    }

    void unreadablePairingIsNotNew() {
        QVERIFY_EXCEPTION_THROWN(Pairing::decode("corrupt"), QString);
    }
};
QTEST_GUILESS_MAIN(HttpTest)
#include "http_test.moc"
