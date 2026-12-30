#include "rdp_peer.h"
#include "session.h"
#include <QScopeGuard>
#include <QTest>
#include <sheprdr_rdp.h>

// Observe both the clipboard-enabled and clipboard-free entry points without
// substituting a connection. The peer actually completes the RDP handshake.
static std::atomic<SheprdrMediaSession *> mic, camera;
static std::atomic_bool untrustedInput;

extern "C" {
SheprdrRDPSession *__real_sheprdr_rdp_start_tile(const SheprdrRDPOptions *);
SheprdrRDPSession *__real_sheprdr_rdp_start(const SheprdrRDPOptions *);

static void observe(const SheprdrRDPOptions *options) {
    mic = options->microphone;
    camera = options->camera;
    if (!options->certificate_sha256 && (mic || camera)) untrustedInput = true;
}

SheprdrRDPSession *__wrap_sheprdr_rdp_start_tile(const SheprdrRDPOptions *options) {
    observe(options);
    return __real_sheprdr_rdp_start_tile(options);
}

SheprdrRDPSession *__wrap_sheprdr_rdp_start(const SheprdrRDPOptions *options) {
    observe(options);
    return __real_sheprdr_rdp_start(options);
}
}

class InputSessionTest : public QObject {
    Q_OBJECT
private slots:
    void selectsChannelsOnlyAfterTrust_data() {
        QTest::addColumn<bool>("voice");
        QTest::addColumn<bool>("video");
        QTest::newRow("neither") << false << false;
        QTest::newRow("mic") << true << false;
        QTest::newRow("camera") << false << true;
        QTest::newRow("both") << true << true;
    }
    void selectsChannelsOnlyAfterTrust() {
        QFETCH(bool, voice);
        QFETCH(bool, video);
        RdpPeer peer;
        MemoryStore store;
        Profile profile;
        profile.id = "guest";
        profile.host = "127.0.0.1";
        profile.port = peer.serverPort();
        profile.size = QSize(800, 600);
        profile.clipboardMode = video ? "none" : "focused";
        auto control = std::shared_ptr<SheprdrMedia>(sheprdr_media_create(), sheprdr_media_destroy);
        Session session(profile, store, false, {control, voice, video});
        auto finish = qScopeGuard([&] { session.cancel(); session.wait(); });
        bool asked = false;
        connect(&session, &Session::prompt, &session, [&] { asked = true; });
        session.start();
        QTRY_VERIFY(asked);
        QVERIFY(!untrustedInput && !session.mediaSession(SHEPRDR_CAMERA));
        session.answer("approved");
        auto connected = [&] {
            bool ready = false;
            session.withRdp([&](auto *) { ready = true; });
            return ready;
        };
        QTRY_VERIFY(connected());
        auto audio = session.mediaSession(SHEPRDR_MICROPHONE);
        auto picture = session.mediaSession(SHEPRDR_CAMERA);
        QCOMPARE(bool(audio), voice);
        QCOMPARE(bool(picture), video);
        QCOMPARE(mic.load(), audio.get());
        QCOMPARE(camera.load(), picture.get());
        if (voice && video) QCOMPARE(audio.get(), picture.get());

        auto link = audio ? audio : picture;
        if (!link) return;
        auto kind = voice ? SHEPRDR_MICROPHONE : SHEPRDR_CAMERA;
        auto grant = sheprdr_media_request(link.get(), kind, 1);
        QVERIFY(grant && sheprdr_media_permission(link.get(), kind, grant, true));
        session.cancel();
        QVERIFY(!session.mediaSession(kind));
        QCOMPARE(sheprdr_media_status(link.get(), kind).state, SHEPRDR_MEDIA_OFF);
        QVERIFY(!sheprdr_media_request(link.get(), kind, 1));
    }
};

QTEST_MAIN(InputSessionTest)
#include "input_session_test.moc"
