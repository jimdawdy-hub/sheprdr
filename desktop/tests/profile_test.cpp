#include "profile.h"
#include "input.h"
#include <QTest>

class ProfileTest : public QObject {
    Q_OBJECT
private slots:
    void clipboardOptions() {
        const QByteArray tile = "\n[[tiles]]\nid='studio'\nlabel='Studio'\nkind='moonlight'\n"
            "host='studio.example'\napp='Desktop'\ncodec='h264'\nwidth=800\nheight=600\nfps=30\n";
        for (const auto &option : {"mode='invalid'", "mode=1", "max_bytes=0",
                                   "max_bytes=1048577", "max_bytes=2.5"})
            QVERIFY_EXCEPTION_THROWN(profiles(QByteArray("[clipboard]\n") + option + tile), QString);
        QVERIFY_EXCEPTION_THROWN(profiles("clipboard=false" + tile), QString);
        for (const auto &option : {"ssh_target='-bad'", "ssh_target='a b'", "session_type='bad'",
                                   "clipboard_session='orphan'", "ssh_target='lab'\nclipboard_session='-'"})
            QVERIFY_EXCEPTION_THROWN(profiles(tile + option), QString);
    }

    void readsClipboard() {
        const QByteArray tile = "\n[[tiles]]\nid='studio'\nlabel='Studio'\nkind='moonlight'\n"
            "host='studio.example'\napp='Desktop'\ncodec='h264'\nwidth=800\nheight=600\nfps=30\n";
        auto defaults = profiles(tile).first();
        QCOMPARE(defaults.clipboardMode, "focused");
        QCOMPARE(defaults.maxBytes, 1 << 20);
        QCOMPARE(defaults.sessionType, "wayland");
        for (auto mode : {"focused", "none", "shared", "mac_to_guest"}) {
            auto p = profiles(QByteArray("[clipboard]\nmax_bytes=23\nmode='") + mode + "'" + tile +
                              "ssh_target='lab'\nclipboard_session='c2'\nsession_type='x11'").first();
            QCOMPARE(p.clipboardMode, mode);
            QCOMPARE(p.maxBytes, 23);
            QCOMPARE(p.sshTarget, "lab");
            QCOMPARE(p.clipboardSession, "c2");
            QCOMPARE(p.sessionType, "x11");
        }
    }

    void readsWorkspace() {
        auto tiles = profiles(R"(
            [window]
            auto_reconnect = true
            [[tiles]]
            kind = "mac_anchor"
            [[tiles]]
            kind = "rdp"
            id = "work"
            label = 'Lab #1'
            host = "lab.example"
            username = 'DOMAIN\alex'
            port = 3390
            width = 1280
            height = 800
            certificate_sha256 = "AA:BB:CC:DD:AA:BB:CC:DD:AA:BB:CC:DD:AA:BB:CC:DD:AA:BB:CC:DD:AA:BB:CC:DD:AA:BB:CC:DD:AA:BB:CC:DD"
            [workspaces]
            Compare = ["work"]
        )");
        QCOMPARE(tiles.size(), 1);
        const auto &p = tiles.front();
        QCOMPARE(p.label, "Lab #1");
        QCOMPARE(p.host, "lab.example");
        QCOMPARE(p.username, "DOMAIN\\alex");
        QCOMPARE(p.port, 3390);
        QCOMPARE(p.size, QSize(1280, 800));
        QCOMPARE(p.pin, QByteArray("aabbccdd").repeated(8));
    }

    void rejectsInvalidProfile() {
        const QByteArray base = R"(
            [[tiles]]
            id="work"
            label="Lab"
            kind="rdp"
            host="localhost"
            width=1024
            height=768
        )";
        for (auto option : {"port=65536", "port=-1", "port=0", "port='3389'",
                            "port=3389\ncertificate_sha256='bad'", "port=3389\npassword=''",
                            "port=3389\nusername=1", "port=3389\ncertificate_sha256=42"})
            QVERIFY_EXCEPTION_THROWN(profiles(base + option), QString);
        QVERIFY_EXCEPTION_THROWN(profiles("[[tiles]]\nkind='rdp'"), QString);
        QVERIFY_EXCEPTION_THROWN(profiles("[window]"), QString);
        QVERIFY_EXCEPTION_THROWN(profiles(base + "port=3389" + base + "port=3389"), QString);
    }

    void connectionFields_data() {
        QTest::addColumn<QByteArray>("field");
        QTest::newRow("control in username") << QByteArray("username=\"alex\\nlab\"");
        QTest::newRow("long UTF-8 username") << ("username='" + QByteArray("é").repeated(128) + "'");
        QTest::newRow("unexpected app") << QByteArray("app='Desktop'");
        QTest::newRow("unexpected codec") << QByteArray("codec='h264'");
        QTest::newRow("unexpected fps") << QByteArray("fps=30");
    }

    void connectionFields() {
        QFETCH(QByteArray, field);
        const QByteArray rdp = "[[tiles]]\nid='lab'\nlabel='Lab'\nkind='rdp'\n"
                               "host='lab.example'\nport=3389\nwidth=1280\nheight=720\n";
        QVERIFY_EXCEPTION_THROWN(profiles(rdp + field), QString);
    }

    void invalidHosts() {
        const QByteArray rdp = "[[tiles]]\nid='lab'\nlabel='Lab'\nkind='rdp'\n"
                               "port=3389\nwidth=1280\nheight=720\nhost=";
        for (auto host : {"'-lab.example'", "'lab-.example'", "'lab_name'", "'::1%2'"})
            QVERIFY_EXCEPTION_THROWN(profiles(rdp + host), QString);
        QCOMPARE(profiles(rdp + "'lab-2.example.'").first().host, "lab-2.example.");
        QCOMPARE(profiles(rdp + "'::1'").first().host, "::1");
    }

    void physicalKeys() {
        QCOMPARE(physicalKey(38), 0x41);  // A
        QCOMPARE(physicalKey(37), 0xa2);  // Left Ctrl
        QCOMPARE(physicalKey(105), 0x1a3); // Right Ctrl, extended
        QCOMPARE(physicalKey(133), 0x15b); // Super
        QCOMPARE(physicalKey(23), 9); // Tab
        QCOMPARE(physicalKey(0), 0);
        QCOMPARE(physicalKey(512), 0);
    }
};
QTEST_GUILESS_MAIN(ProfileTest)
#include "profile_test.moc"
