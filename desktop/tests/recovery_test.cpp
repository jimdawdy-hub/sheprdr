#include "fakes.h"
#include "session.h"
#include "sunshine_http.h"
#include "tile.h"
#include <QNetworkReply>
#include <QSignalSpy>
#include <QTest>
#include <QTimer>

namespace {
// Exercise the reply and deadline paths without opening a socket.
class FailedReply final : public QNetworkReply {
public:
    void finish(NetworkError error, int status = 0) {
        if (status) setAttribute(QNetworkRequest::HttpStatusCodeAttribute, status);
        setError(error, "Simulated failure");
        setFinished(true);
        emit finished();
    }
    void abort() override { finish(OperationCanceledError); }
    qint64 readData(char *, qint64) override { return -1; }
};
}

class RecoveryTest : public QObject {
    Q_OBJECT
private slots:
    void sunshineFailure_data() {
        using E = QNetworkReply;
        QTest::addColumn<E::NetworkError>("error");
        QTest::addColumn<int>("status");
        QTest::addColumn<bool>("retry");
        QTest::newRow("refused after probe") << E::ConnectionRefusedError << 0 << true;
        QTest::newRow("lost connection") << E::RemoteHostClosedError << 0 << true;
        QTest::newRow("host lookup") << E::HostNotFoundError << 0 << true;
        QTest::newRow("timeout") << E::TimeoutError << 0 << true;
        QTest::newRow("temporary failure") << E::TemporaryNetworkFailureError << 0 << true;
        QTest::newRow("network session") << E::NetworkSessionFailedError << 0 << true;
        QTest::newRow("cancelled") << E::OperationCanceledError << 0 << false;
        QTest::newRow("TLS handshake") << E::SslHandshakeFailedError << 0 << false;
        QTest::newRow("authentication") << E::AuthenticationRequiredError << 401 << false;
        QTest::newRow("app missing") << E::ContentNotFoundError << 404 << false;
        QTest::newRow("disconnect after rejection") << E::RemoteHostClosedError << 403 << false;
        QTest::newRow("unknown") << E::UnknownNetworkError << 0 << false;
    }

    void sunshineFailure() {
        QFETCH(QNetworkReply::NetworkError, error);
        QFETCH(int, status);
        QFETCH(bool, retry);
        Pairing pairing;
        bool transient = false;
        SunshineHttp http{"test.invalid", 47984, pairing, {}, true, &transient};
        FailedReply reply;
        reply.finish(error, status);
        QVERIFY_THROWS_EXCEPTION(QString, http.readReply(&reply, 5));
        QCOMPARE(transient, retry);
    }

    void sunshineDeadline() {
        Pairing pairing;
        bool transient = false;
        SunshineHttp http{"test.invalid", 47984, pairing, {}, true, &transient};
        FailedReply reply;
        QVERIFY_THROWS_EXCEPTION(QString, http.readReply(&reply, 0));
        QCOMPARE(reply.error(), QNetworkReply::OperationCanceledError);
        QVERIFY(transient);
    }

    void changedCertificateStopsRetry() {
        Pairing pairing;
        bool transient = false;
        SunshineHttp http{"test.invalid", 47984, pairing, {}, true, &transient};
        FailedReply reply;
        QTimer::singleShot(0, &reply, [&] { emit reply.encrypted(); });
        try {
            http.readReply(&reply, 5);
            QFAIL("Missing certificate accepted");
        } catch (const QString &reason) {
            QVERIFY(reason.contains("certificate changed"));
        }
        QVERIFY(!transient);
    }

    void cancellationOverridesTransportFailure() {
        Pairing pairing;
        std::stop_source stop;
        bool transient = false;
        SunshineHttp http{"test.invalid", 47984, pairing, stop.get_token(), true, &transient};
        FailedReply reply;
        QTimer::singleShot(0, &reply, [&] {
            stop.request_stop();
            reply.finish(QNetworkReply::RemoteHostClosedError);
        });
        QVERIFY_THROWS_EXCEPTION(QString, http.readReply(&reply, 5));
        QVERIFY(!transient);
    }

    void missingPairingStopsRetry() {
        Profile profile;
        profile.host = "test.invalid";
        profile.app = "Desktop";
        profile.size = QSize(800, 600);
        MemoryStore store;
        Session session(profile, store, false);
        session.requireSavedLogin();
        QSignalSpy prompts(&session, &Session::prompt);
        QSignalSpy updates(&session, &Session::status);
        session.start();
        if (!session.wait(3000)) {
            session.cancel();
            session.wait();
            QFAIL("Automatic recovery did not stop for missing pairing");
        }
        QVERIFY(prompts.isEmpty());
        QCOMPARE(updates.size(), 1);
        QVERIFY(updates.first().first().toString().contains("Pairing required"));
        QVERIFY(!session.networkFailure());
    }

    void resetBackoff_data() {
        QTest::addColumn<bool>("sleep");
        QTest::newRow("wake") << true;
        QTest::newRow("new route") << false;
    }

    void resetBackoff() {
        QFETCH(bool, sleep);
        Profile profile;
        profile.autoReconnect = false; // Do not subscribe to real network events.
        MemoryStore store;
        Tile tile(profile, store);
        tile.eligible = true;
        for (int seconds : {2, 4, 8, 16, 30}) {
            tile.sessionEnded(true);
            QCOMPARE(tile.retry->interval(), seconds * 1000);
        }
        if (sleep) {
            tile.prepareForSleep(true);
            QVERIFY(!tile.retry->isActive());
            tile.prepareForSleep(false);
        } else {
            tile.routeChanged("org.freedesktop.NetworkManager", {{"PrimaryConnection", "test"}}, {});
        }
        // Simulate a failed probe synchronously, before any timer can fire.
        tile.scheduleRetry();
        QCOMPARE(tile.retry->interval(), 2000);
        tile.scheduleRetry();
        QCOMPARE(tile.retry->interval(), 4000);
    }
};

QTEST_MAIN(RecoveryTest)
#include "recovery_test.moc"
