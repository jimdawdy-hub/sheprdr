#include "launcher.h"
#include "fakes.h"
#include "roster_stream.h"
#include <QAction>
#include <QCheckBox>
#include <QDialog>
#include <QFile>
#include <QLabel>
#include <QListWidget>
#include <QMenu>
#include <QPointer>
#include <QPushButton>
#include <QScrollBar>
#include <QStatusBar>
#include <QTemporaryDir>
#include <QTest>
#include <csignal>

namespace {
const QByteArray desktops = R"(
[[tiles]]
id = "a"
label = "Lab"
kind = "rdp"
host = "lab.test"
width = 800
height = 600
port = 3389

[[tiles]]
id = "b"
label = "Studio"
kind = "moonlight"
host = "studio.test"
app = "Desktop"
codec = "h264"
fps = 30
width = 800
height = 600
)";
const QByteArray snapshot = R"({"schemaVersion":1,"stream":"watch","type":"snapshot","receivedAt":"2026-01-02T03:04:05Z","target":{"space":"test.space"},"data":{"filter":"roster","connection":{"connected":true},"agents":[{"id":"1","name":"Build.bot","reportedStatus":"idle","activity":"Example"},{"id":"2","name":"build.bot","reportedStatus":"busy"}]}}
)";

QByteArray readFile(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray{};
}

void writeFile(const QString &path, const QByteArray &data) {
    QFile file(path);
    QVERIFY(file.open(QIODevice::WriteOnly));
    QCOMPARE(file.write(data), data.size());
}

struct Fixture {
    QTemporaryDir dir;
    MemoryStore store;
    const QString path = dir.filePath("workspace.toml");
    const QString program = dir.filePath("test observer");

    void prepare(QByteArray enabled = "enabled = true\n",
                 QByteArray body = "cat \"$0.input\"\nexec /bin/sleep 20\n") {
        QVERIFY(dir.isValid());
        writeFile(program, "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$0.args\"\n"
                           "echo $$ >> \"$0.pids\"\n" + body);
        QVERIFY(QFile::setPermissions(program, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        writeFile(program + ".input", snapshot);
        writeFile(path, "[cotal]\n" + enabled + "executable = '" + program.toUtf8() +
                        "'\nspace = 'test.space'\n[cotal.agent_tiles]\n'Build.bot' = 'b' # keep\n" + desktops);
    }
};

QListWidgetItem *row(QListWidget *list, const QString &name) {
    return list->findItems(name, Qt::MatchStartsWith | Qt::MatchCaseSensitive).value(0);
}
}

class RosterTest : public QObject {
    Q_OBJECT
private slots:
    void splitRecordsAndScope() {
        RosterStream stream("test.space");
        QCOMPARE(stream.health(), "Connecting");
        stream.append(QByteArray(snapshot).replace("test.space", "unrelated") +
                      QByteArray(snapshot).replace("roster", "messages"));
        QVERIFY(stream.agents.isEmpty());
        auto bytes = QByteArray(snapshot).replace("Build.bot", "Build.🌻").replace("\"2\"", "\"1\"");
        auto split = bytes.indexOf("🌻") + 2;
        stream.append(bytes.first(split));
        QVERIFY(stream.agents.isEmpty());
        stream.append(bytes.sliced(split));
        QCOMPARE(stream.health(), "Healthy");
        QCOMPARE(stream.agents.size(), 1);
        QCOMPARE(stream.agents.first().name, "Build.🌻");
        QCOMPARE(stream.agents.first().activity, "Example");
        QCOMPARE(stream.updated.toUTC().toString(Qt::ISODate), "2026-01-02T03:04:05Z");
        stream.append(QByteArray(snapshot).replace("\"connected\":true", "\"connected\":true,\"warningReported\":true"));
        QVERIFY(stream.current());
        QCOMPARE(stream.health(), "Degraded");
        QVERIFY(stream.explanation().contains("warning"));
    }

    void staleUntilFreshSnapshot() {
        RosterStream stream("test.space");
        auto connection = [](QByteArray data) {
            return "{\"schemaVersion\":1,\"stream\":\"watch\",\"type\":\"connection\","
                   "\"target\":{\"space\":\"test.space\"},\"data\":{" + data + "}}\n";
        };
        auto gap = connection("\"reason\":\"Entries left the bounded observer window.\"").replace("\"connection\"", "\"gap\"");
        stream.append(snapshot + gap);
        QVERIFY(stream.current());
        const QList<QByteArray> failures{
            "bad record\n",
            QByteArray(snapshot).replace("\"name\":\"build.bot\"", "\"name\":42"),
            QByteArray(snapshot).replace("Version\":1", "Version\":2"),
            QByteArray(snapshot).replace("true", "false"),
            connection("\"connected\":false"),
            connection("\"connected\":true,\"errorReported\":true"),
            QByteArray(gap).replace("Entries left", "Observer connection changed"),
            "{\"schemaVersion\":1,\"stream\":\"watch\",\"type\":\"error\"}\n",
            "{\"schemaVersion\":1,\"stream\":\"watch\",\"type\":\"end\"}\n"};
        for (const auto &bad : failures) {
            stream.append(bad);
            QVERIFY(!stream.current());
            QVERIFY(!stream.explanation().isEmpty());
            QCOMPARE(stream.agents.size(), 2);
            stream.append(connection("\"connected\":true"));
            QVERIFY(!stream.current());
            stream.append(snapshot);
            QCOMPARE(stream.health(), "Healthy");
        }
    }

    void oversizedAndPartialRecords() {
        RosterStream stream("test.space");
        stream.append(snapshot);
        stream.append(QByteArray(1 << 20, 'x'));
        QVERIFY(stream.current());
        stream.append("x");
        QVERIFY(!stream.current());
        QVERIFY(stream.explanation().contains("1 MiB"));
        stream.append(snapshot); // still part of the same line
        QVERIFY(!stream.current());
        stream.append(snapshot + "{");
        QVERIFY(stream.current());
        stream.disconnected("Stopped");
        QCOMPARE(stream.health(), "Disconnected");
        QCOMPARE(stream.agents.size(), 2);
        stream.append(snapshot);
        QVERIFY(stream.current());
    }

    void optInThroughSettings() {
        Fixture f;
        f.prepare("");
        Launcher window(f.path, f.store);
        window.show();
        QTest::qWait(50);
        QVERIFY(!window.findChild<QListWidget *>("agentRoster"));
        QVERIFY(!QFile::exists(f.program + ".pids"));
        auto toggle = [&] {
            window.findChild<QAction *>("showPreferences")->trigger();
            auto settings = window.findChild<QDialog *>("settings");
            QVERIFY(settings);
            settings->findChild<QCheckBox *>("cotal.enabled")->click();
            settings->findChild<QPushButton *>("savePreferences")->click();
            QTRY_VERIFY(!window.findChild<QDialog *>("settings"));
        };
        toggle();
        QVERIFY(window.findChild<QListWidget *>("agentRoster"));
        QTRY_COMPARE(readFile(f.program + ".args"), "watch\n--space\ntest.space\n--view\nroster\n--json\n");
        toggle();
        QTRY_VERIFY(!window.findChild<QListWidget *>("agentRoster"));
        QVERIFY(!window.findChild<QPushButton *>("meshHealth"));
    }

    void invalidConfigurationNeverStarts() {
        Fixture f;
        f.prepare();
        writeFile(f.path, readFile(f.path).replace("test.space", "-option"));
        Launcher window(f.path, f.store);
        auto health = window.findChild<QPushButton *>("meshHealth");
        QVERIFY(health && health->text().contains("Disconnected"));
        QVERIFY(window.findChild<QLabel *>("meshDetails")->text().contains("space name"));
        QVERIFY(!QFile::exists(f.program + ".pids"));
    }

    void staleRowsAndAutomaticRecovery() {
        Fixture f;
        f.prepare("enabled = true\n",
                  "if [ ! -f \"$0.once\" ]; then\n"
                  "  : > \"$0.once\"\n  cat \"$0.input\"\n  printf '{'\n  exit 23\nfi\n"
                  "cat \"$0.input\"\nexec /bin/sleep 20\n");
        Launcher window(f.path, f.store);
        window.show();
        auto list = window.findChild<QListWidget *>("agentRoster");
        auto details = window.findChild<QLabel *>("meshDetails");
        QVERIFY(list && details);
        QTRY_VERIFY(details->text().contains("23"));
        QVERIFY(row(list, "Build.bot"));
        QVERIFY(!list->isEnabled());
        writeFile(f.program + ".input", QByteArray(snapshot).replace("Build.bot", "Replacement"));
        QTRY_VERIFY(row(list, "Replacement"));
        QVERIFY(list->isEnabled());
        QCOMPARE(readFile(f.program + ".pids").count('\n'), 2);
    }

    void stopsPrivateWatcherAndWrapper() {
        Fixture f;
        f.prepare("enabled = true\n",
                  "trap '' TERM\n/bin/sleep 20 &\necho $! > \"$0.child\"\nwait\n");
        {
            Launcher window(f.path, f.store);
            QVERIFY(window.findChild<QPushButton *>("meshHealth"));
            QTRY_VERIFY(readFile(f.program + ".child").toInt() > 1);
        }
        for (auto suffix : {".pids", ".child"}) {
            int pid = readFile(f.program + suffix).toInt();
            QVERIFY(pid > 1);
            QTRY_VERIFY(::kill(pid, 0) == -1 && errno == ESRCH);
        }
    }

    void untrustedNamesStayPlainAndDistinct() {
        Fixture f;
        f.prepare();
        writeFile(f.program + ".input", QByteArray(snapshot).replace("Build.bot", "Build.\\u0001bot")
                  .replace("Example", "<b>sample</b>\\n\\u202ex")
                  .replace("idle", QByteArray(512, 'x')));
        Launcher window(f.path, f.store);
        window.show();
        auto list = window.findChild<QListWidget *>("agentRoster");
        QVERIFY(list);
        QTRY_VERIFY(row(list, "Build.bot"));
        auto item = row(list, "Build.bot");
        QVERIFY(item->text().size() < 200);
        QVERIFY(!item->toolTip().contains("<b>"));
        QVERIFY(!item->toolTip().contains(QChar(0x202e)));
        QTest::mouseClick(list->viewport(), Qt::LeftButton, {}, list->visualItemRect(item).center());
        QVERIFY(!window.centralWidget()->findChildren<Tile *>().last()->hasFocus());
    }

    void scrollPositionSurvivesStatusUpdate_data() {
        QTest::addColumn<bool>("selected");
        QTest::newRow("no selection") << false;
        QTest::newRow("selection above viewport") << true;
    }

    void scrollPositionSurvivesStatusUpdate() {
        QFETCH(bool, selected);
        Fixture f;
        f.prepare("enabled=true\n",
                  "cat \"$0.input\"\nwhile [ ! -f \"$0.status\" ]; do /bin/sleep 0.02; done\n"
                  "cat \"$0.input\"\nexec /bin/sleep 20\n");
        QByteArray agents;
        for (int i = 0; i < 80; ++i) {
            auto n = QByteArray::number(i);
            agents += "{\"id\":\"agent-" + n + "\",\"name\":\"Agent " + n + "\"},";
        }
        auto input = QByteArray(snapshot).replace("\"agents\":[", "\"agents\":[" + agents);
        writeFile(f.program + ".input", input);
        Launcher window(f.path, f.store);
        window.show();
        auto list = window.findChild<QListWidget *>("agentRoster");
        QVERIFY(list);
        auto scroll = list->verticalScrollBar();
        QTRY_VERIFY(row(list, "Build.bot") && scroll->maximum() > list->viewport()->height());
        if (selected) list->setCurrentItem(row(list, "Build.bot"));
        const int position = scroll->maximum() / 2;
        scroll->setValue(position);
        QVERIFY(list->visualItemRect(row(list, "Build.bot")).bottom() < 0);
        writeFile(f.program + ".input", input.replace("idle", "ready"));
        writeFile(f.program + ".status", "");
        QTRY_VERIFY(row(list, "Build.bot") && row(list, "Build.bot")->text().contains("ready"));
        QCoreApplication::processEvents();
        QCOMPARE(scroll->value(), position);
        if (selected) QCOMPARE(list->currentItem(), row(list, "Build.bot"));
    }

    void selectionFollowsIdentityDuringUpdates() {
        Fixture f;
        f.prepare("enabled=true\n",
                  "cat \"$0.input\"\nfor tag in status replacement; do\n"
                  "  while [ ! -f \"$0.$tag\" ]; do /bin/sleep 0.02; done\n"
                  "  cat \"$0.input\"\ndone\nexec /bin/sleep 20\n");
        Launcher window(f.path, f.store);
        window.show();
        auto list = window.findChild<QListWidget *>("agentRoster");
        auto assign = window.findChild<QPushButton *>("assignAgent");
        QVERIFY(list && assign);
        QTRY_VERIFY(row(list, "build.bot"));
        list->setCurrentItem(row(list, "build.bot"));
        auto change = QByteArray(snapshot).replace("busy", "ready");
        writeFile(f.program + ".input", change);
        writeFile(f.program + ".status", "");
        QTRY_VERIFY(row(list, "build.bot") && row(list, "build.bot")->text().contains("ready"));
        QCOMPARE(list->currentItem(), row(list, "build.bot"));
        QVERIFY(assign->isEnabled());
        assign->click();
        QPointer<QMenu> popup = window.findChild<QMenu *>("agentTiles");
        QVERIFY(popup && popup->isVisible());
        writeFile(f.program + ".input", change.replace("\"2\"", "\"3\"").replace("ready", "away"));
        writeFile(f.program + ".replacement", "");
        QTRY_VERIFY(row(list, "build.bot") && row(list, "build.bot")->text().contains("away"));
        QVERIFY(!popup || !popup->isVisible());
        QVERIFY(!assign->isEnabled());
        QVERIFY(!Document(f.path).cotal.agentTiles.contains("build.bot"));
    }

    void saveAndRemoveExactAssignment() {
        Fixture f;
        f.prepare();
        Launcher window(f.path, f.store);
        window.show();
        auto view = window.centralWidget();
        auto list = window.findChild<QListWidget *>("agentRoster");
        auto assign = window.findChild<QPushButton *>("assignAgent");
        QVERIFY(list && assign);
        QTRY_VERIFY(row(list, "build.bot"));
        auto choose = [&](const QString &id) {
            list->setCurrentItem(row(list, "build.bot"));
            assign->click();
            auto menu = window.findChild<QMenu *>("agentTiles");
            QVERIFY(menu);
            for (auto action : menu->actions()) {
                if (!action->data().isValid() || action->data() != id) continue;
                QTest::mouseClick(menu, Qt::LeftButton, {}, menu->actionGeometry(action).center());
                QTRY_VERIFY(!window.findChild<QMenu *>("agentTiles"));
                return;
            }
            QFAIL("Missing assignment choice");
        };
        auto before = readFile(f.path);
        choose("a");
        QCOMPARE(Document(f.path).cotal.agentTiles.value("build.bot"), "a");
        QVERIFY(readFile(f.path).contains("'Build.bot' = 'b' # keep\n"));
        auto item = row(list, "build.bot");
        QVERIFY(item);
        // The offscreen plugin leaves the main window inactive after closing a popup.
        window.activateWindow();
        QTRY_VERIFY(window.isActiveWindow());
        QTest::mouseClick(list->viewport(), Qt::LeftButton, {}, list->visualItemRect(item).center());
        QCOMPARE(window.focusWidget(), view->findChildren<Tile *>().first());
        QVERIFY(view->findChildren<Tile *>().first()->hasFocus());
        choose("b");
        QCOMPARE(Document(f.path).cotal.agentTiles.value("build.bot"), "b");
        choose("");
        QCOMPARE(readFile(f.path), before);
        QCOMPARE(window.centralWidget(), view);
        QCOMPARE(readFile(f.program + ".pids").count('\n'), 1);

        writeFile(f.path, before + "# external edit\n");
        choose("a");
        QCOMPARE(readFile(f.path), before + "# external edit\n");
        QVERIFY(window.statusBar()->currentMessage().contains("changed on disk"));
    }

    void exactMappingFocusAndRestart() {
        Fixture f;
        f.prepare();
        Launcher window(f.path, f.store);
        window.show();
        window.activateWindow();
        QTRY_VERIFY(window.isActiveWindow());
        auto list = window.findChild<QListWidget *>("agentRoster");
        auto health = window.findChild<QPushButton *>("meshHealth");
        QVERIFY(list && health);
        QTRY_VERIFY(health->text().contains("Healthy"));
        auto agent = row(list, "Build.bot");
        auto other = row(list, "build.bot");
        QVERIFY(agent && other && agent != other);
        QVERIFY(agent->text().contains("idle"));
        QVERIFY(agent->toolTip().contains("Example"));
        auto view = window.centralWidget();
        auto tiles = view->findChildren<Tile *>();
        QCOMPARE(tiles.size(), 2);
        auto target = tiles.last();
        auto click = [list](QListWidgetItem *item) {
            QTest::mouseClick(list->viewport(), Qt::LeftButton, {}, list->visualItemRect(item).center());
        };
        click(other);
        QVERIFY(!target->hasFocus());
        click(agent);
        QTRY_VERIFY(target->hasFocus());
        auto screen = target->findChild<QWidget *>("screen");
        screen->show(); // Simulate a visible picture without starting a connection.
        click(agent);
        QTRY_VERIFY(screen->hasFocus());
        screen->setDisabled(true);
        click(agent);
        QVERIFY(!screen->hasFocus());
        health->click();
        auto details = window.findChild<QLabel *>("meshDetails");
        auto restart = window.findChild<QPushButton *>("restartWatch");
        QVERIFY(details && details->isVisible() && restart && restart->isVisible());
        QVERIFY(details->text().contains("test.space"));
        QVERIFY(details->text().contains("2026-01-02"));
        writeFile(f.program + ".input", QByteArray(snapshot).replace("Build.bot", "Next"));
        restart->click();
        QTRY_VERIFY(row(list, "Next"));
        QVERIFY(!row(list, "Build.bot"));
        QCOMPARE(readFile(f.program + ".pids").count('\n'), 2);
        QCOMPARE(window.centralWidget(), view);
    }
};

QTEST_MAIN(RosterTest)
#include "roster_test.moc"
