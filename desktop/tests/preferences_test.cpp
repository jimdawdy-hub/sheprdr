#include "preferences.h"
#include "fakes.h"
#include "launcher.h"
#include <QTemporaryDir>
#include <QFile>
#include <QLabel>
#include <QCheckBox>
#include <QLineEdit>
#include <QRadioButton>
#include <QSpinBox>
#include <QTabWidget>
#include <QTest>

class PreferencesTest : public QObject {
    Q_OBJECT
    const QByteArray source = "[window]\r\nzoom_hotkey = 'Control+Alt+8' # overview\r\n"
                              "mac_hotkey = 'cmd+9'\r\nnumber_shortcuts = false\r\n"
                              "[clipboard]\r\nmode = 'none' # local\r\nmax_bytes = 4_096\r\n"
                              "[[tiles]]\r\nid = '雪'\r\nnote = '''\r\n[cotal]\r\nenabled=true\r\n'''";
private slots:
    void tabsAndDefaults() {
        Preferences prefs(source);
        const auto tabs = prefs.findChild<QTabWidget *>();
        QVERIFY(tabs);
        QCOMPARE(tabs->count(), 3);
        QCOMPARE(tabs->tabText(0), "Keybindings");
        QCOMPARE(tabs->tabText(1), "Clipboard");
        QCOMPARE(tabs->tabText(2), "Integrations");
        QVERIFY(!prefs.findChild<QCheckBox *>("keys.numberShortcuts")->isChecked());
        QVERIFY(prefs.findChild<QRadioButton *>("clipboard.none")->isChecked());
        QCOMPARE(prefs.findChild<QSpinBox *>("clipboard.max_bytes")->value(), 4096);
        QVERIFY(!prefs.findChild<QCheckBox *>("cotal.enabled")->isChecked());
        QCOMPARE(prefs.findChild<QLineEdit *>("cotal.executable")->text(), "~/.local/bin/cotal");
        QCOMPARE(prefs.findChild<QLineEdit *>("cotal.space")->text(), "main");
        QCOMPARE(prefs.apply(source), source);
    }

    void keybindingsRoundTrip() {
        Preferences prefs(source);
        auto zoom = prefs.findChild<QLineEdit *>("keys.zoom");
        auto local = prefs.findChild<QLineEdit *>("keys.mac");
        QVERIFY(zoom && local);
        QCOMPARE(zoom->text(), "ctrl+opt+8");
        zoom->setText("Shift + Control + Return");
        local->setText("option+9");
        prefs.findChild<QCheckBox *>("keys.numberShortcuts")->click();
        auto expected = source;
        expected.replace("'Control+Alt+8'", "\"ctrl+shift+enter\"").replace("'cmd+9'", "\"opt+9\"");
        expected.replace("number_shortcuts = false", "number_shortcuts = true");
        QCOMPARE(prefs.apply(source), expected);
        QCOMPARE(Preferences(expected).apply(expected), expected);
    }

    void invalidOrConflictingKeys() {
        Preferences prefs(source);
        auto zoom = prefs.findChild<QLineEdit *>("keys.zoom");
        QVERIFY(zoom);
        for (const auto text : {"x", "ctrl+", "ctrl+ctrl+x", "alt+option+8", "cmd+f20",
                                "command+9", "shift+opt+ctrl+q"}) {
            zoom->setText(text);
            QVERIFY_THROWS_EXCEPTION(QString, prefs.apply(source));
        }
    }

    void bindingsReachWorkspace() {
        MemoryStore store;
        QTemporaryDir home;
        auto path = home.filePath("config.toml");
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("[window]\nzoom_hotkey='ctrl+opt+x'\nmac_hotkey='ctrl+opt+h'\nnumber_shortcuts=false\n");
        for (QByteArray id : {"a","b"})
            file.write("[[tiles]]\nid='" + id + "'\nkind='rdp'\nlabel='Desk'\n"
                       "host='lab.example'\nport=3389\nwidth=800\nheight=600\n");
        file.close();
        Launcher window(path, store);
        window.show();
        auto view = window.centralWidget();
        QCOMPARE(view->property("zoomKey").value<QKeyCombination>(), parseShortcut("ctrl+opt+x"));
        QCOMPARE(view->property("releaseKey").value<QKeyCombination>(), parseShortcut("ctrl+opt+h"));
        QCOMPARE(view->property("numberShortcuts"), QVariant(false));
        if (view->findChild<QWidget *>("zoom")) {
            auto tiles = view->findChildren<Tile *>();
            QTest::keyClick(view, Qt::Key_X, Qt::ControlModifier | Qt::AltModifier);
            QTRY_VERIFY(!tiles[1]->isVisible());
            QTest::keyClick(view, Qt::Key_2, Qt::ControlModifier | Qt::AltModifier);
            QVERIFY(!tiles[1]->isVisible());
        }
    }

    void pendingShortcuts() {
        Preferences prefs(source);
        auto note = prefs.findChild<QLabel *>("keys.pending");
        QVERIFY(note);
        QVERIFY(note->text().contains("Zoom") && note->text().contains("number"));
    }

    void shortcutsMatchRuntimeKeys() {
        QCOMPARE(parseShortcut("Control + Alt + Shift + Command + Return"),
                 QKeyCombination(Qt::ControlModifier | Qt::AltModifier | Qt::ShiftModifier | Qt::MetaModifier,
                                 Qt::Key_Return));
        QCOMPARE(parseShortcut("cmd+left"), QKeyCombination(Qt::MetaModifier, Qt::Key_Left));
        QCOMPARE(parseShortcut("Opt+9"), QKeyCombination(Qt::AltModifier, Qt::Key_9));
        QCOMPARE(parseShortcut("ctrl+z"), QKeyCombination(Qt::ControlModifier, Qt::Key_Z));
        for (const auto key : {"ctrl+alt+v", "opt+control+p", "ctrl+shift+option+Q", "ctrl++x",
                               "command+cmd+x", "ctrl+xy", "enter", "bad+tab"})
            QVERIFY_THROWS_EXCEPTION(QString, parseShortcut(key));
    }

    void legacyDefaultsAndNumberShortcuts() {
        Preferences starter(QByteArray{});
        auto starterLocal = starter.findChild<QLineEdit *>("keys.mac");
        QVERIFY(starterLocal);
        QCOMPARE(starterLocal->text(), "ctrl+opt+m");
        QCOMPARE(starter.findChild<QLineEdit *>("keys.zoom")->text(), "ctrl+opt+z");
        const QByteArray legacy = "[[tiles]]\nid='a'\n";
        Preferences prefs(legacy);
        QCOMPARE(prefs.findChild<QLineEdit *>("keys.mac")->text(), "ctrl+opt+shift+z");
        auto zoom = prefs.findChild<QLineEdit *>("keys.zoom");
        QCOMPARE(zoom->text(), "ctrl+opt+z");
        QCOMPARE(prefs.apply(legacy), legacy);
        zoom->setText("ctrl+alt+1");
        QVERIFY_THROWS_EXCEPTION(QString, prefs.apply(legacy));
        prefs.findChild<QCheckBox *>("keys.numberShortcuts")->click();
        const auto updated = prefs.apply(legacy);
        QVERIFY(updated.contains("zoom_hotkey = \"ctrl+opt+1\""));
        QVERIFY(!updated.contains("mac_hotkey"));
        Preferences reopened(updated);
        QCOMPARE(reopened.findChild<QLineEdit *>("keys.mac")->text(), "ctrl+opt+shift+z");
        reopened.findChild<QCheckBox *>("keys.numberShortcuts")->click();
        QVERIFY_THROWS_EXCEPTION(QString, reopened.apply(updated));
    }

    void keepsExplicitMacShortcuts() {
        const QByteArray mac = "[window]\nzoom_hotkey='ctrl+opt+shift+z'\nmac_hotkey='ctrl+opt+shift+m'\n";
        Preferences prefs(mac);
        auto zoom = prefs.findChild<QLineEdit *>("keys.zoom");
        QVERIFY(zoom);
        QCOMPARE(zoom->text(), "ctrl+opt+shift+z");
        QCOMPARE(prefs.findChild<QLineEdit *>("keys.mac")->text(), "ctrl+opt+shift+m");
        QCOMPARE(prefs.apply(mac), mac);
    }

    void clipboardModesAndLimits() {
        Preferences prefs(source);
        auto limit = prefs.findChild<QSpinBox *>("clipboard.max_bytes");
        QVERIFY(limit);
        QCOMPARE(limit->minimum(), 1);
        QCOMPARE(limit->maximum(), 1048576);
        for (const QByteArray mode : {"shared", "mac_to_guest", "focused", "none"}) {
            auto button = prefs.findChild<QRadioButton *>("clipboard." + QString::fromLatin1(mode));
            QVERIFY(button);
            button->click();
            auto expected = source;
            if (mode != "none") expected.replace("'none'", '"' + mode + '"');
            QCOMPARE(prefs.apply(source), expected);
        }
        limit->setValue(1);
        QCOMPARE(prefs.apply(source), QByteArray(source).replace("4_096", "1"));
    }

    void integrationEditsPreserveAssignments() {
        const auto input = source + "\r\n[cotal.agent_tiles]\r\n'example' = '雪'\r\n";
        Preferences prefs(input);
        auto enabled = prefs.findChild<QCheckBox *>("cotal.enabled");
        QVERIFY(enabled);
        enabled->click();
        prefs.findChild<QLineEdit *>("cotal.executable")->setText("/opt/Example Tools/cotal");
        prefs.findChild<QLineEdit *>("cotal.space")->setText("test.space-2");
        const auto edited = prefs.apply(input);
        QVERIFY(edited.startsWith(input));
        Preferences reopened(edited);
        QVERIFY(reopened.findChild<QCheckBox *>("cotal.enabled")->isChecked());
        QCOMPARE(reopened.findChild<QLineEdit *>("cotal.executable")->text(), "/opt/Example Tools/cotal");
        QCOMPARE(reopened.findChild<QLineEdit *>("cotal.space")->text(), "test.space-2");
        QCOMPARE(reopened.apply(edited), edited);
    }

    void invalidCotalFields() {
        Preferences prefs(source);
        auto path = prefs.findChild<QLineEdit *>("cotal.executable");
        auto space = prefs.findChild<QLineEdit *>("cotal.space");
        QVERIFY(path && space);
        for (const auto text : {"cotal", "/", "~/", "relative/tool"}) {
            path->setText(text);
            QVERIFY_THROWS_EXCEPTION(QString, prefs.apply(source));
        }
        path->setText("~/bin/cotal");
        for (const auto text : {"", "-option", "two words", "name/path"}) {
            space->setText(text);
            QVERIFY_THROWS_EXCEPTION(QString, prefs.apply(source));
        }
    }

    void enablingCotalRequiresTheDisplayedExecutable() {
        Preferences prefs(source);
        prefs.findChild<QCheckBox *>("cotal.enabled")->click();
        const auto external = source + "\r\n[cotal]\r\nexecutable='/opt/other/cotal'\r\n";
        QVERIFY_THROWS_EXCEPTION(QString, prefs.apply(external));
        const auto saved = prefs.apply(source);
        QVERIFY(saved.endsWith("[cotal]\r\nenabled = true\r\n"));
    }

    void rejectsInvalidClipboardDefaults() {
        for (const auto setting : {"max_bytes = 0", "max_bytes = 1048577", "max_bytes = '50'", "mode = 'bad'"})
            QVERIFY_THROWS_EXCEPTION(QString, Preferences{QByteArray("[clipboard]\n") + setting});
    }

    void preservesIndependentEditsAndRejectsConflicts() {
        Preferences prefs(source);
        auto mode = prefs.findChild<QRadioButton *>("clipboard.focused");
        QVERIFY(mode);
        mode->click();
        const auto current = QByteArray(source).replace("4_096", "8192").replace("'cmd+9'", "'cmd+7'");
        const auto updated = QByteArray(current).replace("'none'", "\"focused\"");
        QCOMPARE(prefs.apply(current), updated);
        QCOMPARE(prefs.apply(updated), updated);
        QVERIFY_THROWS_EXCEPTION(QString, prefs.apply(QByteArray(source).replace("'none'", "'shared'")));
        prefs.findChild<QLineEdit *>("keys.zoom")->setText("cmd+7");
        QVERIFY_THROWS_EXCEPTION(QString, prefs.apply(current));
    }
};
QTEST_MAIN(PreferencesTest)
#include "preferences_test.moc"
