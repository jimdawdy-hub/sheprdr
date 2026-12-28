#include "launcher.h"
#include "keys.h"
#include "discovery.h"
#include "rdp_peer.h"
#include "fakes.h"
#include "tile.h"
#include <QAction>
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QFile>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QPushButton>
#include <QSpinBox>
#include <QStatusBar>
#include <QTemporaryDir>
#include <QTest>

class SetupTest : public QObject {
    Q_OBJECT
    static QByteArray bytes(const QString &path) {
        QFile file(path);
        return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
    }
    static void click(QWidget &w, const char *name) {
        auto b = w.findChild<QPushButton *>(name);
        QVERIFY(b);
        b->click();
    }
private slots:
    void firstRun() {
        MemoryStore store;
        QTemporaryDir home;
        auto path = home.filePath("new/config.toml");
        Launcher window(path, store);
        window.show();
        auto setup = window.findChild<QDialog *>("setup");
        QVERIFY(setup);
        QTRY_VERIFY(setup->isVisible());
        QVERIFY(!QFile::exists(path));
        auto address = setup->findChild<QLineEdit *>("host");
        QVERIFY(address);
        address->setText("lab.example");
        click(*setup, "saveProfile");
        auto first = bytes(path);
        QVERIFY(first.contains("mac_anchor"));
        QCOMPARE(profiles(first).first().host, "lab.example");
        QVERIFY(!(QFile::permissions(path) & (QFileDevice::ReadOther | QFileDevice::ReadGroup)));
        auto list = setup->findChild<QListWidget *>("profiles");
        QVERIFY(list);
        QCOMPARE(list->count(), 1);
        click(*setup, "add");
        address->setText("studio.example");
        auto protocol = setup->findChild<QComboBox *>("kind");
        QVERIFY(protocol);
        protocol->setCurrentIndex(1);
        click(*setup, "saveProfile");
        QCOMPARE(list->count(), 2);
        auto two = profiles(bytes(path));
        QCOMPARE(two.size(), 2);
        QCOMPARE(two.last().app, "Desktop");
        click(*setup, "up");
        QCOMPARE(list->currentRow(), 0);
        click(*setup, "toggle");
        QCOMPARE(profiles(bytes(path)).size(), 2);
        QCOMPARE(window.centralWidget()->findChildren<Tile *>().size(), 1);
        click(*setup, "toggle");
        setup->close();
        Launcher reopened(path, store);
        QCOMPARE(reopened.findChildren<Tile *>().size(), 2);
        QCOMPARE(reopened.findChildren<QLabel *>("title").first()->text(), "studio.example");
    }

    void preserveAndConflict() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        QFile disk(path);
        const QByteArray extra = "# retain\n[future]\nunknown = 'a # b'\n";
        QVERIFY(disk.open(QIODevice::WriteOnly));
        disk.write(extra + "[[tiles]]\nid='desk'\nlabel='Old' # note\nkind='rdp'\n"
                   "port=3389\nhost='desk.example'\nwidth=1280\nheight=720\n"
                   "dynamic_resolution = true\n[tiles.other]\nx = 12\n");
        disk.close();
        MemoryStore store;
        Launcher window(path, store);
        window.show();
        auto action = window.findChild<QAction *>("showSetup");
        QVERIFY(action);
        action->trigger();
        auto label = window.findChild<QLineEdit *>("label");
        QVERIFY(label);
        label->setText("Renamed");
        click(window, "saveProfile");
        auto contents = bytes(path);
        QCOMPARE(profiles(contents).first().label, "Renamed");
        QVERIFY(contents.startsWith(extra));
        QVERIFY(contents.contains("# note"));
        QVERIFY(contents.endsWith("dynamic_resolution = true\n[tiles.other]\nx = 12\n"));
        label->setText("Race");
        QVERIFY(disk.open(QIODevice::Append));
        disk.write("# changed elsewhere\n");
        disk.close();
        auto changed = bytes(path);
        click(window, "saveProfile");
        QVERIFY(bytes(path) == changed);
        QVERIFY(!window.findChild<QLabel *>("setupStatus")->text().isEmpty());
    }

    void otherTiles() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        QFile disk(path);
        QVERIFY(disk.open(QIODevice::WriteOnly));
        disk.write("[navigator]\norder=['a','extra','b']\n[[tiles]]\nid='extra'\nkind='future'\nlabel='Extra'\n");
        for (QByteArray id : {"a", "b"})
            disk.write("[[tiles]]\nid='" + id + "'\nlabel='Desk'\nkind='rdp'\nport=3389\n"
                       "host='desk.example'\nwidth=1280\nheight=720\n");
        disk.close();
        MemoryStore store;
        Launcher window(path, store);
        window.findChild<QAction *>("showSetup")->trigger();
        click(window, "down");
        auto saved = bytes(path);
        QVERIFY(saved.left(saved.indexOf("[[tiles]]")).contains("extra"));
        QCOMPARE(Document(path).order(), QStringList({"b", "a"}));
    }

    void sshValidation() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        MemoryStore store;
        Launcher window(path, store);
        window.findChild<QLineEdit *>("host")->setText("lab.example");
        auto target = window.findChild<QLineEdit *>("ssh_target");
        target->setText("-o");
        click(window, "saveProfile");
        QVERIFY(!QFile::exists(path));
        target->setText("studio.example");
        window.findChild<QLineEdit *>("clipboard_session")->setText("bad login");
        click(window, "saveProfile");
        QVERIFY(!QFile::exists(path));
    }

    void scrollOverSettings() {
        QTemporaryDir home;
        MemoryStore store;
        Launcher window(home.filePath("config.toml"), store);
        window.show();
        auto port = window.findChild<QSpinBox *>("port");
        auto reconnect = window.findChild<QComboBox *>("auto_reconnect");
        QVERIFY(port && reconnect);
        window.findChild<QLineEdit *>("host")->setFocus();
        auto value = port->value();
        auto index = reconnect->currentIndex();
        for (auto field : QList<QWidget *>{port, reconnect}) {
            QVERIFY(!field->hasFocus());
            QWheelEvent wheel(QPointF(5, 5), QPointF(5, 5), {}, QPoint(0, -120),
                              Qt::NoButton, Qt::NoModifier, Qt::ScrollUpdate, false);
            QApplication::sendEvent(field, &wheel);
            QVERIFY(!wheel.isAccepted());
        }
        QCOMPARE(port->value(), value);
        QCOMPARE(reconnect->currentIndex(), index);
    }

    void hostSettings() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        MemoryStore store;
        Launcher window(path, store);
        window.findChild<QLineEdit *>("host")->setText("desk.example");
        auto usage = window.findChild<QCheckBox *>("telemetry");
        auto directory = window.findChild<QLineEdit *>("upload_directory");
        auto mac = window.findChild<QLineEdit *>("wake_mac");
        auto reconnect = window.findChild<QComboBox *>("auto_reconnect");
        QVERIFY(usage && directory && mac && reconnect);
        usage->setChecked(true);
        click(window, "saveProfile");
        QVERIFY(!QFile::exists(path));
        window.findChild<QLineEdit *>("ssh_target")->setText("guest.example");
        directory->setText("~/../other");
        click(window, "saveProfile");
        QVERIFY(!QFile::exists(path));
        directory->setText("~/Work");
        mac->setText("01:00:00:00:00:01");
        click(window, "saveProfile");
        QVERIFY(!QFile::exists(path));
        mac->setText("02:00:00:00:00:01");
        reconnect->setCurrentIndex(2);
        click(window, "saveProfile");
        Document saved(path);
        QVERIFY(!saved.all.isEmpty());
        auto id = saved.all.first().id;
        auto fields = saved.fields(id);
        QVERIFY(fields.value("telemetry").toBool());
        QCOMPARE(fields.value("upload_directory").toString(), "~/Work");
        QCOMPARE(fields.value("wake_mac").toString(), "02:00:00:00:00:01");
        QCOMPARE(fields.value("auto_reconnect"), QVariant(false));
        usage->setChecked(false);
        reconnect->setCurrentIndex(0);
        click(window, "saveProfile");
        fields = Document(path).fields(id);
        QVERIFY(!fields.contains("auto_reconnect"));
        QVERIFY(!fields.value("telemetry").toBool());
        QCOMPARE(fields.value("upload_directory").toString(), "~/Work");
    }

    void announcedDesktops() {
        auto address = QHostAddress(QHostAddress::LocalHost).toString().toUtf8();
        auto record = [&](QByteArray service, QByteArray port) {
            return "=;lan;IPv4;Lab;" + service + ";local;lab.example;" + address + ";" + port + ";\n";
        };
        auto rdp = record("_rdp._tcp", "3390");
        auto sunshine = record("_nvstream._tcp", "47989");
        auto results = announcements(rdp + rdp + sunshine + record("_other._tcp","123") +
                                     record("_rdp._tcp", "65537") + "=;broken\n");
        QCOMPARE(results.size(), 2);
        QCOMPARE(results.first().label, "lab.example");
        QCOMPARE(results.first().port, 3390);
        QVERIFY(results.first().host.toUtf8() == address);
        QCOMPARE(results.last().app, "Desktop");
    }

    void testConnection() {
        QTemporaryDir home;
        MemoryStore store;
        RdpPeer peer;
        auto path = home.filePath("config.toml");
        Launcher window(path, store);
        window.show();
        auto setup = window.findChild<QDialog *>("setup");
        QVERIFY(setup->findChild<QPushButton *>("scan"));
        auto address = setup->findChild<QLineEdit *>("host");
        address->setText(QHostAddress(QHostAddress::LocalHost).toString());
        setup->findChild<QSpinBox *>("port")->setValue(peer.serverPort());
        click(*setup, "testConnection");
        auto result = setup->findChild<QLabel *>("setupStatus");
        QTRY_VERIFY_WITH_TIMEOUT(result->text().contains("RDP responded"), 4000);
        QVERIFY(!QFile::exists(path));
        QVERIFY(store.values.isEmpty());
        QCOMPARE(peer.frames.load(), 0);
    }

    void fallbackShortcut_data() {
        QTest::addColumn<QByteArray>("binding");
        QTest::newRow("reserved") << QByteArray("mac_hotkey='ctrl+opt+v'");
        QTest::newRow("zoom-only") << QByteArray("zoom_hotkey='ctrl+opt+shift+z'");
        QTest::newRow("duplicate") << QByteArray("mac_hotkey='ctrl+opt+z'\nzoom_hotkey='ctrl+opt+z'");
        QTest::newRow("unsupported") << QByteArray("zoom_hotkey='ctrl+unknown'");
    }

    void fallbackShortcut() {
        QFETCH(QByteArray, binding);
        QTemporaryDir home;
        MemoryStore store;
        auto path = home.filePath("config.toml");
        auto source = "[window]\n" + binding + "\n# keep\n[[tiles]]\nid='lab'\nlabel='Lab'\n"
                      "kind='rdp'\nhost='lab.example'\nport=3389\nwidth=800\nheight=600\n";
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write(source);
        file.close();
        try {
            Launcher window(path, store);
            QVERIFY(window.statusBar()->currentMessage().contains("hotkey"));
            window.findChild<QAction *>("showPreferences")->trigger();
            auto keys = window.findChild<QLineEdit *>("keys.mac");
            QVERIFY(keys);
            QCOMPARE(bytes(path), source);
            keys->setText("ctrl+opt+r");
            window.findChild<QLineEdit *>("keys.zoom")->setText("ctrl+opt+x");
            click(window, "savePreferences");
            QVERIFY(bytes(path).contains("# keep"));
            QCOMPARE(Document(path).release, QString("ctrl+opt+r"));
        } catch (const QString &) {
            QFAIL("An unsupported shortcut prevented the workspace from opening");
        }
    }

    void releaseShortcut() {
        QTemporaryDir home;
        MemoryStore store;
        RdpPeer server;
        auto path = home.filePath("config.toml");
        QFile disk(path);
        QVERIFY(disk.open(QIODevice::WriteOnly));
        disk.write("[window]\nmac_hotkey='ctrl+opt+r'\n[[tiles]]\nkind='rdp'\nid='lab'\n"
                   "label='Lab'\nwidth=800\nheight=600\nhost='" +
                   QHostAddress(QHostAddress::LocalHost).toString().toUtf8() + "'\nport=" +
                   QByteArray::number(server.serverPort()) + "\ncertificate_sha256='" + server.identity.pin() + "'\n");
        disk.close();
        Launcher window(path, store);
        window.show();
        window.activateWindow();
        click(window, "connection");
        auto screen = window.findChild<QWidget *>("screen");
        QTRY_VERIFY(screen->isVisible());
        QTest::mouseClick(screen, Qt::LeftButton);
        QTRY_VERIFY(screen->hasFocus());
        sendKey(38, true);
        QTRY_COMPARE(server.presses.load(), 1);
        QTest::keyClick(screen, Qt::Key_R, Qt::ControlModifier | Qt::AltModifier);
        QVERIFY(!screen->hasFocus());
        QTRY_COMPARE(server.releases.load(), 1);
    }

    void settings() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        MemoryStore store;
        Launcher window(path, store);
        window.show();
        auto menu = window.findChild<QAction *>("showPreferences");
        QVERIFY(menu);
        window.findChild<QDialog *>("setup")->close();
        menu->trigger();
        auto panel = window.findChild<QDialog *>("settings");
        QVERIFY(panel);
        auto limit = panel->findChild<QSpinBox *>();
        QVERIFY(limit);
        limit->setValue(4096);
        click(*panel, "savePreferences");
        QVERIFY(bytes(path).contains("max_bytes = 4096"));
    }
};
QTEST_MAIN(SetupTest)
#include "setup_test.moc"
