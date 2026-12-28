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
#include <QInputDialog>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMenu>
#include <QMessageBox>
#include <QPointer>
#include <QPushButton>
#include <QSpinBox>
#include <QStatusBar>
#include <QTcpServer>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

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
    static QByteArray groupSource() {
        QByteArray text = "# keep\n[navigator]\norder=['c','extra','a','b'] # order\n"
                          "hidden=['b','extra'] # hidden\nfuture=42\n"
                          "[workspaces]\nOther=['a'] # untouched\n"
                          "'R&D' = [\n  'b', # inside\n  'c'\n] # group\n"
                          "[[tiles]]\nid='extra'\nkind='future'\nlabel='Extra'\n";
        for (QByteArray id : {"a", "b", "c"})
            text += "[[tiles]]\nid='" + id + "'\nlabel='" + id + "'\nkind='rdp'\nhost='" +
                    id + ".test'\nport=3389\nwidth=800\nheight=600\n";
        return text.replace("\n", "\r\n");
    }
    static QAction *namedAction(QMenu *menu, const QString &name) {
        if (menu)
            for (auto action : menu->actions())
                if (action->data().toString() == name) return action;
        return nullptr;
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
        if (QGuiApplication::platformName() == "wayland") {
            // A mapped dialog behind the workspace cannot take input.
            QVERIFY(QTest::qWaitForWindowExposed(&window));
            QTRY_VERIFY(setup->isActiveWindow());
        }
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

    void invalidWorkspace_data() {
        QTest::addColumn<QByteArray>("entry");
        QTest::newRow("blank name") << QByteArray("'   ' = ['a']");
        QTest::newRow("duplicate") << QByteArray("Team = ['a', 'a']");
        QTest::newRow("missing") << QByteArray("Team = ['unknown']");
        QTest::newRow("local") << QByteArray("Team = ['mac']");
        QTest::newRow("not a list") << QByteArray("Team = 'a'");
    }

    void invalidWorkspace() {
        QFETCH(QByteArray, entry);
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        Document doc(path);
        doc.save(doc.source + "\n[[tiles]]\nid='a'\nlabel='A'\nkind='rdp'\nhost='a.test'\n"
                              "port=3389\nwidth=800\nheight=600\n");
        const auto before = doc.source;
        QVERIFY_THROWS_EXCEPTION(QString, doc.save(before + "[workspaces]\n" + entry + "\n"));
        QCOMPARE(doc.source, before);
        QCOMPARE(bytes(path), before);
    }

    void saveWorkspace_data() {
        QTest::addColumn<QString>("name");
        QTest::newRow("new") << QString("Équipe #1 = \"Build.test\"");
        QTest::newRow("replace") << QString("R&D");
    }

    void saveWorkspace() {
        QFETCH(QString, name);
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        const auto original = groupSource();
        Document(path).save(original);
        MemoryStore store;
        Launcher window(path, store);
        window.show();
        const auto session = window.centralWidget();
        auto menu = window.findChild<QMenu *>("workspaces");
        QVERIFY(menu);
        auto save = menu->findChild<QAction *>("saveWorkspace");
        QVERIFY(save);
        save->trigger();
        auto input = window.findChild<QInputDialog *>();
        QVERIFY(input && input->isVisible());
        input->setTextValue("  " + name + "  ");
        input->accept();
        QCOMPARE(window.centralWidget(), session);
        const auto saved = Document(path).workspaces;
        QVERIFY(namedAction(menu, name));
        QCOMPARE(saved.value(name), QStringList({"c", "a"}));
        QCOMPARE(saved.value("Other"), QStringList({"a"}));
        QCOMPARE(saved.size(), name == "R&D" ? 2 : 3);
        const auto after = bytes(path);
        QVERIFY(after.startsWith(original.first(original.indexOf("[workspaces]"))));
        QVERIFY(after.endsWith(original.sliced(original.indexOf("[[tiles]]"))));
        QVERIFY(after.contains("Other=['a'] # untouched\r\n"));
        QVERIFY(after.contains("# inside\r\n"));
        QVERIFY(after.contains("# group\r\n"));
    }

    void workspaceConflict_data() {
        QTest::addColumn<QByteArray>("original");
        QTest::newRow("changed group") << groupSource();
        QTest::newRow("same members") << groupSource().replace("Other=['a']", "Other=['c','a']");
    }

    void workspaceConflict() {
        QFETCH(QByteArray, original);
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        Document(path).save(original);
        MemoryStore store;
        Launcher window(path, store);
        auto save = window.findChild<QAction *>("saveWorkspace");
        QVERIFY(save);
        save->trigger();
        auto input = window.findChild<QInputDialog *>();
        QVERIFY(input);
        auto edited = groupSource().replace("Other=['a']", "Other=['b']") + "# outside edit\r\n";
        Document(path).save(edited);
        input->setTextValue("Other");
        input->accept();
        QCOMPARE(bytes(path), edited);
        QVERIFY(window.statusBar()->currentMessage().contains("changed on disk"));
    }

    void deleteOnlySelectedWorkspace() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        const auto original = groupSource();
        Document(path).save(original);
        MemoryStore store;
        Launcher window(path, store);
        window.show();
        auto session = window.centralWidget();
        auto menu = window.findChild<QMenu *>("workspaces");
        auto remove = window.findChild<QMenu *>("deleteWorkspace");
        auto group = namedAction(remove, "R&D");
        QVERIFY(menu && group);
        group->trigger();
        QPointer<QMessageBox> question = window.findChild<QMessageBox *>();
        QVERIFY(question && question->text().contains("R&D"));
        question->reject();
        QTRY_VERIFY(question.isNull());
        QCOMPARE(bytes(path), original);
        group->trigger();
        question = window.findChild<QMessageBox *>();
        QVERIFY(question && question->button(QMessageBox::Yes));
        question->button(QMessageBox::Yes)->click();
        QCOMPARE(window.centralWidget(), session);
        QCOMPARE(Document(path).workspaces.keys(), QStringList{"Other"});
        QVERIFY(namedAction(menu, "Other"));
        QVERIFY(!namedAction(menu, "R&D"));
        QVERIFY(!namedAction(remove, "R&D"));
        const auto after = bytes(path);
        QVERIFY(after.startsWith(original.first(original.indexOf("'R&D'"))));
        QVERIFY(after.contains("# inside\r\n"));
        QVERIFY(after.contains("# group\r\n"));
        QVERIFY(after.endsWith(original.sliced(original.indexOf("[[tiles]]"))));
    }

    void openWorkspaceAndRestoreHosts() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        const auto original = groupSource();
        Document(path).save(original);
        MemoryStore store;
        Launcher window(path, store);
        auto menu = window.findChild<QMenu *>("workspaces");
        auto group = namedAction(menu, "R&D");
        QVERIFY(group);
        QCOMPARE(group->text(), "R&&D");
        group->trigger();
        Document current(path);
        QCOMPARE(current.order(), QStringList({"b", "c", "a"}));
        QCOMPARE(current.visible().size(), 2);
        QCOMPARE(current.visible().first().id, "b");
        QCOMPARE(current.visible().last().id, "c");
        QVERIFY(current.hidden.contains("a"));
        QVERIFY(current.hidden.contains("extra"));
        QVERIFY(current.source.contains("[\"b\", \"extra\", \"c\", \"a\"] # order\r\n"));
        QVERIFY(current.source.endsWith(original.sliced(original.indexOf("future=42"))));
        auto title = window.centralWidget()->findChild<QLabel *>("title");
        QVERIFY(title);
        QCOMPARE(title->text(), "b");
        auto session = window.centralWidget();
        group->trigger();
        QCOMPARE(window.centralWidget(), session);
        auto all = menu->findChild<QAction *>("allHosts");
        QVERIFY(all);
        all->trigger();
        Document restored(path);
        QCOMPARE(restored.order(), current.order());
        QCOMPARE(restored.visible().size(), 3);
        QCOMPARE(restored.hidden, QStringList{"extra"});
        QCOMPARE(restored.workspaces, current.workspaces);
    }

    void cancelWorkspaceSwitch() {
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        const auto original = groupSource();
        Document(path).save(original);
        MemoryStore store;
        Launcher window(path, store);
        auto group = namedAction(window.findChild<QMenu *>("workspaces"), "Other");
        auto connection = window.centralWidget()->findChild<QPushButton *>("connection");
        QVERIFY(group && connection);
        // Exercise the launcher's disconnect guard without starting a connection.
        connection->setText("Disconnect");
        bool asked = false;
        QTimer::singleShot(0, &window, [&] {
            if (auto question = window.findChild<QMessageBox *>()) {
                asked = true;
                question->reject();
            }
        });
        group->trigger();
        QVERIFY(asked);
        QCOMPARE(bytes(path), original);
        QCOMPARE(window.centralWidget()->findChild<QPushButton *>("connection"), connection);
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

    void setupQuit() {
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        auto address = server.serverAddress().toString();
        MemoryStore store;
        QTemporaryDir home;
        Launcher window(home.filePath("config.toml"), store);
        window.show();
        auto setup = window.findChild<QDialog *>("setup");
        QTRY_VERIFY(setup->isVisible());
        setup->findChild<QLineEdit *>("host")->setText(address);
        setup->findChild<QSpinBox *>("port")->setValue(server.serverPort());
        click(*setup, "testConnection");
        QTRY_VERIFY(server.hasPendingConnections());
        auto connection = server.nextPendingConnection();
        QTRY_VERIFY(connection->bytesAvailable() > 0);
        QElapsedTimer clock;
        clock.start();
        QVERIFY(QMetaObject::invokeMethod(qApp, "aboutToQuit"));
        QVERIFY(clock.elapsed() < 1500);
        QTRY_COMPARE_WITH_TIMEOUT(connection->state(), QAbstractSocket::UnconnectedState, 500);
    }

    void testConnection() {
        QTemporaryDir home;
        MemoryStore store;
        RdpPeer peer;
        auto path = home.filePath("config.toml");
        Launcher window(path, store);
        window.show();
        auto setup = window.findChild<QDialog *>("setup");
        QTRY_VERIFY(setup->isVisible());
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

    void doctorQuit() {
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        auto address = server.serverAddress().toString();
        MemoryStore store;
        Profile p;
        p.host = address;
        p.port = server.serverPort();
        Tile tile(p, store);
        tile.show();
        tile.findChild<QPushButton *>("doctor")->click();
        QTRY_VERIFY(server.hasPendingConnections());
        auto connection = server.nextPendingConnection();
        QTRY_VERIFY(connection->bytesAvailable() > 0);
        QElapsedTimer clock;
        clock.start();
        QVERIFY(QMetaObject::invokeMethod(qApp, "aboutToQuit"));
        QVERIFY(clock.elapsed() < 1500);
        QTRY_COMPARE_WITH_TIMEOUT(connection->state(), QAbstractSocket::UnconnectedState, 500);
    }

    void connectionDoctor() {
        QTemporaryDir home;
        MemoryStore store;
        RdpPeer peer;
        QFile file(home.filePath("config.toml"));
        QVERIFY(file.open(QIODevice::WriteOnly));
        auto address = QHostAddress(QHostAddress::LocalHost).toString().toUtf8();
        file.write("[[tiles]]\nid='desk'\nlabel='Desk'\nkind='rdp'\nhost='" + address +
                   "'\nport=" + QByteArray::number(peer.serverPort()) +
                   "\nwidth=800\nheight=600\ncertificate_sha256='" + QByteArray(64, '1') + "'\n");
        file.close();
        auto before = bytes(file.fileName());
        Launcher window(file.fileName(), store);
        window.show();
        auto button = window.findChild<QPushButton *>("connection");
        QVERIFY(button);
        button->click();
        QTRY_COMPARE(button->text(), "Reconnect");
        auto doctor = window.findChild<QPushButton *>("doctor");
        QVERIFY(doctor && doctor->isVisible());
        doctor->click();
        auto report = window.findChild<QLabel *>("doctorReport");
        QVERIFY(report);
        QTRY_VERIFY(report->text().contains("RDP responded"));
        QVERIFY(report->text().contains("certificate changed"));
        QCOMPARE(peer.frames.load(), 0);
        QVERIFY(store.values.isEmpty());
        click(window, "editProfile");
        QTRY_VERIFY(window.findChild<QDialog *>("setup"));
        QCOMPARE(window.findChild<QLineEdit *>("host")->text().toUtf8(), address);
        QCOMPARE(bytes(file.fileName()), before);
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
        auto setup = window.findChild<QDialog *>("setup");
        QTRY_VERIFY(setup->isVisible());
        setup->close();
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
