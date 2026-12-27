#include "profile.h"
#include "input.h"
#include <QTest>

class ProfileTest : public QObject {
    Q_OBJECT
private slots:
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
