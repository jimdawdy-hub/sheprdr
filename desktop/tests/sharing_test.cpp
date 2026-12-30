#include "linux/capture.h"
#include "linux/media_privacy.h"
#include "rdp_peer.h"
#include "sharing.h"
#include "workspace.h"
#include <QAction>
#include <QComboBox>
#include <QDialog>
#include <QLabel>
#include <QPushButton>
#include <QScopeGuard>
#include <QTest>
#include <QToolButton>
#include <sheprdr_rdp.h>

namespace {
std::atomic_int recording{}, filming{}, delivered{};
std::atomic_bool missing{}, blockList{};
QString audioDevice, videoDevice;

Profile remote(RdpPeer &peer, QString id) {
    Profile p;
    p.id = p.label = id;
    p.host = "127.0.0.1";
    p.port = peer.serverPort();
    p.size = QSize(800, 600);
    p.pin = peer.identity.pin();
    p.autoReconnect = false;
    return p;
}
}

// The real UI, permission controller and RDP loop run together. Only device
// access is replaced. These definitions take the place of the platform objects.
QList<MediaInput> microphones(std::stop_token stop) {
    while (blockList && !stop.stop_requested()) QThread::msleep(1);
    return {{"default", "Default"}, {"second", "Desk mic"}};
}

QList<MediaInput> cameras(std::stop_token) {
    return {{"usb", "USB camera"}};
}

QString recordMicrophone(std::stop_token stop, const QString &id, uint32_t rate, AudioSink send) {
    if (rate != 16000) return "Unexpected sample rate";
    audioDevice = id;
    ++recording;
    auto release = qScopeGuard([] { --recording; });
    int16_t samples[160] = {123};
    while (!stop.stop_requested()) {
        if (missing) return "Input removed";
        send(samples, 160);
        QThread::msleep(10);
    }
    return {};
}

QString recordCamera(std::stop_token stop, const QString &id, SheprdrCameraFormat format,
                     std::function<bool()> ready, VideoSink send) {
    if (format.width != 1280 || format.height != 720 || format.fps != 30) return "Wrong video size";
    videoDevice = id;
    ++filming;
    auto release = qScopeGuard([] { --filming; });
    const uint8_t key[] = {1, 2, 3};
    while (!stop.stop_requested()) {
        if (ready() && send(key, sizeof(key), true)) ++delivered;
        QThread::msleep(5);
    }
    return {};
}

class SharingTest : public QObject {
    Q_OBJECT
    static void approve(MediaSharing &sharing, int index = 0) {
        QTRY_VERIFY(sharing.prompt);
        auto dialog = sharing.prompt.data();
        auto choices = dialog->findChild<QComboBox *>("devices");
        auto confirm = dialog->findChild<QPushButton *>("share");
        QVERIFY(confirm && choices);
        QTRY_VERIFY(confirm->isEnabled());
        choices->setCurrentIndex(index);
        confirm->click();
        QVERIFY(!sharing.prompt);
    }

private slots:
    void cleanup() {
        missing = blockList = false;
        delivered = 0;
        QCOMPARE(recording.load(), 0);
        QCOMPARE(filming.load(), 0);
    }

    void consentAndRelease() {
        MemoryStore store;
        RdpPeer peer;
        Workspace window({remote(peer, "Studio")}, store);
        window.show();
        auto sharing = window.findChild<MediaSharing *>();
        auto tile = window.findChild<Tile *>();
        auto mic = tile->findChild<QToolButton *>("microphone");
        auto camera = tile->findChild<QToolButton *>("camera");
        auto all = window.findChild<QPushButton *>("stopMedia");
        QVERIFY(sharing && mic && camera && all);
        QVERIFY(mic->isHidden() && camera->isHidden() && sharing->isHidden());
        window.findChild<QAction *>("enableMicrophone")->setChecked(true);
        window.findChild<QAction *>("enableCamera")->setChecked(true);
        QVERIFY(!mic->isEnabled() && !camera->isEnabled());
        auto connection = tile->findChild<QPushButton *>("connection");
        connection->click();
        QTRY_VERIFY(mic->isEnabled() && camera->isEnabled());
        bool allowed = false;
        sharing->canShare = [&] { return allowed; };
        mic->click();
        QVERIFY(!sharing->prompt);
        QVERIFY(sharing->status->text().contains("screen lock"));
        QVERIFY(sharing->status->text().contains("Hyprland"));
        allowed = true;
        mic->click();
        QVERIFY(sharing->prompt);
        QVERIFY(sharing->prompt->findChild<QLabel *>("destination")->text().contains("Studio"));
        sharing->prompt->reject();
        QCOMPARE(recording.load(), 0);
        mic->click();
        approve(*sharing, 1);
        QVERIFY(all->isVisible());
        QVERIFY(mic->text().contains("Ready"));
        auto link = sharing->routes[SHEPRDR_MICROPHONE].link;
        QVERIFY(link);
        QCOMPARE(recording.load(), 0);
        auto open = sheprdr_media_guest_open_microphone(link.get(), 16000, 160);
        QVERIFY(open);
        QTRY_COMPARE(recording.load(), 1);
        QCOMPARE(audioDevice, "second");
        int16_t pcm[160]{};
        auto received = [&] {
            auto status = sheprdr_media_status(link.get(), SHEPRDR_MICROPHONE);
            return sheprdr_media_take(link.get(), SHEPRDR_MICROPHONE, status.capture, pcm, sizeof(pcm),
                                       sheprdr_rdp_clock_ms());
        };
        QTRY_VERIFY(0 < received() || pcm[0] == 123);
        QCOMPARE(pcm[0], 123);
        QVERIFY(sheprdr_media_guest_close(link.get(), SHEPRDR_MICROPHONE, open));
        QTRY_COMPARE(recording.load(), 0);
        QVERIFY(mic->text().contains("Ready"));
        QVERIFY(sheprdr_media_guest_open_microphone(link.get(), 16000, 160));
        QTRY_COMPARE(recording.load(), 1);

        camera->click();
        approve(*sharing);
        auto video = sheprdr_media_status(link.get(), SHEPRDR_CAMERA);
        QVERIFY(video.grant);
        QCOMPARE(filming.load(), 0);
        QVERIFY(sheprdr_media_guest_open_camera(link.get(), video.grant));
        QTRY_COMPARE(delivered.load(), 1);
        QCOMPARE(videoDevice, "usb");
        QCOMPARE(recording.load(), 1);
        window.findChild<QToolButton *>("zoom")->click();
        QVERIFY(all->isVisible());
        all->click();
        QCOMPARE(recording.load(), 0);
        QCOMPARE(filming.load(), 0);
        QCOMPARE(sheprdr_media_status(link.get(), SHEPRDR_CAMERA).state, SHEPRDR_MEDIA_OFF);
        QCOMPARE(sheprdr_media_status(link.get(), SHEPRDR_MICROPHONE).state, SHEPRDR_MEDIA_OFF);
        QVERIFY(sharing->isHidden());

        mic->click();
        approve(*sharing);
        QTRY_COMPARE(recording.load(), 1);
        auto privacy = window.findChild<MediaPrivacy *>();
        QVERIFY(privacy);
        emit privacy->interrupted();
        QCOMPARE(recording.load(), 0);
        QVERIFY(sharing->isHidden());
        blockList = true;
        mic->click();
        QVERIFY(sharing->prompt && all->isVisible());
        emit privacy->interrupted();
        blockList = false;
        QVERIFY(!sharing->prompt && sharing->isHidden());
        mic->click();
        approve(*sharing);
        QTRY_COMPARE(recording.load(), 1);
        missing = true;
        QTRY_VERIFY(sharing->routes[SHEPRDR_MICROPHONE].link == nullptr);
        QCOMPARE(recording.load(), 0);
        missing = false;
        mic->click();
        approve(*sharing);
        QTRY_COMPARE(recording.load(), 1);
        connection->click();
        QCOMPARE(recording.load(), 0);
        QTRY_VERIFY(connection->isEnabled());
        connection->click();
        QTRY_VERIFY(mic->isEnabled());
        QVERIFY(!sharing->routes[SHEPRDR_MICROPHONE].link);
        mic->click();
        connection->click();
        QVERIFY(!sharing->prompt);
    }

    void moveNeedsConfirmation() {
        MemoryStore store;
        RdpPeer peer;
        Workspace window({remote(peer, "Alpha"), remote(peer, "Beta")}, store);
        window.show();
        auto sharing = window.findChild<MediaSharing *>();
        sharing->canShare = [] { return true; };
        auto enable = window.findChild<QAction *>("enableMicrophone");
        enable->setChecked(true);
        auto tiles = window.findChildren<Tile *>();
        QCOMPARE(tiles.size(), 2);
        for (auto tile : tiles) tile->findChild<QPushButton *>("connection")->click();
        auto first = tiles[0]->findChild<QToolButton *>("microphone");
        auto second = tiles[1]->findChild<QToolButton *>("microphone");
        QTRY_VERIFY(first->isEnabled() && second->isEnabled());
        first->click();
        approve(*sharing);
        auto link = sharing->routes[SHEPRDR_MICROPHONE].link;
        QVERIFY(sheprdr_media_guest_open_microphone(link.get(), 16000, 160));
        QTRY_COMPARE(recording.load(), 1);
        second->click();
        QVERIFY(sharing->prompt);
        auto message = sharing->prompt->findChild<QLabel *>("destination")->text();
        QVERIFY(message.contains("Alpha") && message.contains("Beta"));
        sharing->prompt->reject();
        QCOMPARE(recording.load(), 1);
        second->click();
        approve(*sharing);
        QCOMPARE(recording.load(), 0);
        QCOMPARE(sheprdr_media_status(link.get(), SHEPRDR_MICROPHONE).state, SHEPRDR_MEDIA_OFF);
        QVERIFY(second->text().contains("Ready"));
        enable->setChecked(false);
        QVERIFY(!sharing->routes[SHEPRDR_MICROPHONE].link);
        QVERIFY(second->isHidden() && first->isHidden());
    }
};

QTEST_MAIN(SharingTest)
#include "sharing_test.moc"
