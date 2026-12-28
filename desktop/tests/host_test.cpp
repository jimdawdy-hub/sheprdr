#include "tile.h"
#include "host.h"
#include "fakes.h"
#include <QAction>
#include <QDropEvent>
#include <QLabel>
#include <QMessageBox>
#include <QMenu>
#include <optional>
#include <QMimeData>
#include <QPushButton>
#include <QTemporaryDir>
#include <QTest>
#include <QToolButton>

class HostTest : public QObject {
    Q_OBJECT
    const QByteArray config = R"(
        [[tiles]]
        id = "lab"
        label = "Lab"
        kind = "rdp"
        host = "lab.example"
        port = 3389
        width = 800
        height = 600
    )";

private slots:
    void packetsAndUsage() {
        const auto packet = HostTools::wakePacket("02:00:00:00:00:01");
        QCOMPARE(packet, QByteArray(6, char(0xff)) + QByteArray::fromHex("020000000001").repeated(16));
        QCOMPARE(packet, HostTools::wakePacket("02-00-00-00-00-01"));
        QVERIFY(HostTools::wakePacket("00:00:00:00:00:00").isEmpty());
        QVERIFY(HostTools::wakePacket("ff:ff:ff:ff:ff:ff").isEmpty());
        QByteArray data = "cpu 2 0 0 12 0 0 0 0\ncpu 6 0 0 18 0 0 0 0\n"
                          "MemTotal: 8192 kB\nMemAvailable: 3072 kB\n";
        auto brief = HostTools::usage(data);
        QVERIFY(brief.contains("CPU 40%") && brief.contains("RAM 5/8 MiB"));
        QVERIFY(!brief.contains("GPU"));
        auto full = HostTools::usage(data + "62, 41, 123, 4096\n");
        QVERIFY(full.contains("GPU 62%") && full.contains("123/4096 MiB") && full.contains("41"));
        QVERIFY(HostTools::usage("unavailable").isEmpty());
        QVERIFY(HostTools::usage(data.replace("cpu 6", "cpu 1")).isEmpty());
    }

    void screenDestroyed() {
        auto p = profiles(config + "ssh_target='guest.example'").first();
        QWidget tile;
        std::optional<QWidget> screen(std::in_place, &tile);
        HostTools tools(p, &tile, &*screen, {}, {});
        tile.show();
        auto upload = tools.findChild<QAction *>("upload");
        QVERIFY(upload);
        tools.menu()->aboutToShow();
        QVERIFY(upload->isEnabled());
        screen.emplace(&tile); // A different widget reuses the same address.
        screen->show();
        tools.menu()->aboutToShow();
        QVERIFY(!upload->isEnabled());
    }

    void actions() {
        QTemporaryDir folder;
        auto fake = folder.filePath("fixture");
        QFile program(fake);
        QVERIFY(program.open(QIODevice::WriteOnly));
        program.write(
            "#!/bin/bash\n"
            "set -eu\n"
            "cd \"$(dirname \"$0\")\"\n"
            "[[ \"$*\" == *BatchMode=yes* && \"$*\" == *StrictHostKeyChecking=yes* && \"$*\" == *\" -- guest.example\"* ]] || exit 1\n"
            "case \"$*\" in\n"
            "    *\"/proc/stat\"*) printf 'cpu 0 0 0 0 0 0 0 0\\ncpu 2 0 0 2 0 0 0 0\\nMemTotal: 2048 kB\\nMemAvailable: 1024 kB\\n';;\n"
            "    *\"sudo -n systemctl restart xrdp\") touch restarted; sleep 0.4;;\n"
            "    *\"systemctl --user restart sunshine\") touch streamed; sleep 0.4; exit 1;;\n"
            "    *\"-b -\"*)\n"
            "        read -r dest\n"
            "        read -r cmd file part\n"
            "        read -r mv temp final\n"
            "        [[ \"$dest\" == \"@cd ./Downloads\" && \"$cmd\" == \"@put\" && \"$part\" == .sheprdr-*.part && \"$mv\" == \"@rename\" && \"$temp\" == \"$part\" ]] || exit 1\n"
            "        [[ \"$final\" == '\"./local file\"' ]] || exit 1\n"
            "        test -f \"${file//\\\"/}\"\n"
            "        touch uploaded;;\n"
            "    *) exit 1;;\n"
            "esac\n");
        program.close();
        QVERIFY(program.setPermissions(QFileDevice::ReadOwner | QFileDevice::ExeOwner));
        auto p = profiles(config + "ssh_target='guest.example'\ntelemetry=true").first();
        QWidget tile, screen(&tile);
        HostTools tools(p, &tile, &screen, fake, fake);
        tile.show();
        screen.show();
        tools.sample();
        QTRY_VERIFY_WITH_TIMEOUT(tools.toolTip().contains("CPU 50%"), 2000);
        auto restart = tools.findChild<QAction *>("restartService");
        QVERIFY(restart);
        auto confirm = [&](bool yes) {
            auto dialog = tile.findChild<QMessageBox *>();
            QVERIFY(dialog && dialog->text().contains("guest.example"));
            dialog->button(yes ? QMessageBox::Yes : QMessageBox::Cancel)->click();
            QTRY_VERIFY(!tile.findChild<QMessageBox *>());
        };
        restart->trigger();
        confirm(false);
        QTest::qWait(100);
        QVERIFY(!QFile::exists(folder.filePath("restarted")));
        restart->trigger();
        confirm(true);
        QTRY_VERIFY_WITH_TIMEOUT(QFile::exists(folder.filePath("restarted")), 2000);
        screen.hide();
        QTRY_VERIFY(restart->isEnabled());
        QCOMPARE(tools.text(), "Restarted");
        screen.show();
        p.app = "Desktop";
        HostTools stream(p, &tile, &screen, fake, fake);
        stream.findChild<QAction *>("restartService")->trigger();
        confirm(true);
        QTRY_VERIFY_WITH_TIMEOUT(QFile::exists(folder.filePath("streamed")), 2000);
        screen.hide();
        QTRY_VERIFY(stream.findChild<QAction *>("restartService")->isEnabled());
        QCOMPARE(stream.text(), "Host error");
        screen.show();
        auto path = folder.filePath("local file");
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("fixture");
        file.close();
        const auto local = QUrl::fromLocalFile(path);
        auto link = folder.filePath("alias");
        QVERIFY(QFile::link(path, link));
        for (auto urls : {QList<QUrl>{local, local}, {QUrl::fromLocalFile(link)}, {QUrl::fromLocalFile(folder.path())}}) {
            tools.upload(urls);
            QVERIFY(!tile.findChild<QMessageBox *>());
        }
        tools.upload({local});
        confirm(false);
        QVERIFY(!QFile::exists(folder.filePath("uploaded")));
        tools.upload({local});
        QVERIFY(file.rename(path + ".old"));
        QVERIFY(QFile::copy(path + ".old", path));
        confirm(true);
        QTRY_VERIFY(restart->isEnabled());
        QVERIFY(!QFile::exists(folder.filePath("uploaded")));
        QMimeData data;
        data.setUrls({local});
        QDragEnterEvent drag(QPoint(5, 5), Qt::CopyAction | Qt::MoveAction, &data, Qt::LeftButton, {});
        QApplication::sendEvent(&tile, &drag);
        QVERIFY(drag.isAccepted());
        QDropEvent drop({5, 5}, Qt::CopyAction | Qt::MoveAction, &data, Qt::LeftButton, {});
        QApplication::sendEvent(&tile, &drop);
        QVERIFY(drop.isAccepted());
        QCOMPARE(drop.dropAction(), Qt::CopyAction);
        confirm(true);
        QTRY_VERIFY_WITH_TIMEOUT(QFile::exists(folder.filePath("uploaded")), 2500);
        QTRY_VERIFY(restart->isEnabled());
    }

    void localSftp() {
        if (!QFile::exists("/usr/lib/ssh/sftp-server")) QSKIP("OpenSSH server fixture unavailable");
        QTemporaryDir folder;
        QVERIFY(QDir(folder.path()).mkdir("Downloads"));
        QFile program(folder.filePath("local-sftp"));
        QVERIFY(program.open(QIODevice::WriteOnly));
        program.write("#!/bin/sh\ncd \"$(dirname \"$0\")\" || exit 1\n"
                      "batch=$(cat)\n"
                      "case \"$batch\" in *\"${XDG_CACHE_HOME:-$HOME/.cache}/\"*) ;; *) exit 1;; esac\n"
                      "printf '%s\\n' \"$batch\" | /usr/bin/sftp -q -D /usr/lib/ssh/sftp-server -b -\n");
        program.close();
        QVERIFY(program.setPermissions(QFileDevice::ReadOwner | QFileDevice::ExeOwner));
        auto p = profiles(config + "ssh_target='guest.example'").first();
        QWidget tile, screen(&tile);
        HostTools tools(p, &tile, &screen, program.fileName(), program.fileName());
        tile.show();
        const QString name = "example [1] \"sample\"";
        QFile source(folder.filePath(name));
        QVERIFY(source.open(QIODevice::WriteOnly));
        auto content = QUuid::createUuid().toByteArray();
        source.write(content);
        source.close();
        tools.upload({QUrl::fromLocalFile(source.fileName())});
        auto dialog = tile.findChild<QMessageBox *>();
        QVERIFY(dialog);
        dialog->button(QMessageBox::Yes)->click();
        QTRY_VERIFY_WITH_TIMEOUT(tools.findChild<QAction *>("restartService")->isEnabled(), 4000);
        QCOMPARE(tools.text(), "Uploaded 1/1");
        QFile uploaded(folder.filePath("Downloads/" + name));
        QVERIFY(uploaded.open(QIODevice::ReadOnly));
        QVERIFY(uploaded.readAll() == content);
        QVERIFY(!(uploaded.permissions() & (QFile::ReadGroup | QFile::ReadOther)));
    }

    void settings() {
        for (auto field : {"telemetry=true", "telemetry=2", "upload_directory='~/../other'",
                           "upload_directory='~/folder;other'", "wake_mac='01:00:00:00:00:01'",
                           "wake_mac='00-00-00-00-00-00'", "wake_mac='01'"})
            QVERIFY_EXCEPTION_THROWN(profiles(config + field), QString);
        MemoryStore store;
        Tile noTools(profiles(config).first(), store);
        QVERIFY(!noTools.findChild<QToolButton *>("hostTools"));
        Tile wake(profiles(config + "wake_mac='02:00:00:00:00:01'").first(), store);
        QVERIFY(wake.findChild<QAction *>("wake"));
        QVERIFY(!wake.findChild<QAction *>("restartService"));
        Tile ssh(profiles(config + "ssh_target='guest.example'").first(), store);
        QVERIFY(ssh.findChild<QAction *>("restartService"));
        QVERIFY(ssh.findChild<QAction *>("upload"));
        QVERIFY(!ssh.findChild<QAction *>("wake"));
    }
};
QTEST_MAIN(HostTest)
#include "host_test.moc"
