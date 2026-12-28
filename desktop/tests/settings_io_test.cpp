#include "settings_io.h"
#include <QTest>

class SettingsIOTest : public QObject {
    Q_OBJECT
private slots:
    void editsOnlyMatchingTile() {
        const QByteArray before = "\xef\xbb\xbf# Édition\r\n"
                                  "[[tiles]]\r\nid = 'first'\r\nlabel = 'old'\r\n"
                                  "note = '''\r\n[[tiles]]\r\nid = 'second'\r\nlabel = 'old'\r\n'''\r\n"
                                  "  [[ 'tiles' ]] # two\r\nid = 'second'\r\n"
                                  "  'label'  = ";
        const QByteArray after = "  # keep 🐑\r\nextra = { future = true }\r\n"
                                 "[tiles.other]\r\nlabel = 'old'";
        const auto edited = patchSettings(before + "\"\"\"旧 # 🐑\r\nmore\"\"\"" + after,
                                          "tiles", {{"label", "Café 🐑"}}, "second");
        QCOMPARE(edited, before + "\"Café 🐑\"" + after);
    }

    void mergesTileFieldsWithoutTouchingSubtables() {
        const QByteArray source = "[[tiles]] # a\r\nid='a'\r\nport=0xD3D # original\r\n"
                                  "  username='user#1'  # keep this\r\napp='unused'\r\n"
                                  "[tiles.extra]\r\nfps=25\r\n[[tiles]]\r\nid='b'\r\n";
        const QVariantMap changes{{"id", "a"}, {"port", 3389}, {"username", QVariant{}},
                                  {"app", QVariant{}}, {"fps", 60}, {"enabled", false}};
        const auto edited = patchSettings(source, "tiles", changes, "a");
        QCOMPARE(edited, "[[tiles]] # a\r\nenabled = false\r\nfps = 60\r\nid='a'\r\n"
                         "port=0xD3D # original\r\n  # keep this\r\n"
                         "[tiles.extra]\r\nfps=25\r\n[[tiles]]\r\nid='b'\r\n");
        QCOMPARE(patchSettings(edited, "tiles", changes, "a"), edited);
    }

    void appendsNewTileAndSection() {
        const QByteArray source = "[window]\r\nx=1 # no last newline";
        const auto tile = patchSettings(source, "tiles", {{"id", "b"}, {"width", 1280}}, "b");
        QCOMPARE(tile, source + "\r\n[[tiles]]\r\nid = \"b\"\r\nwidth = 1280\r\n");
        const auto more = patchSettings(tile, "tiles", {{"id", "c"}}, "c");
        QVERIFY(more.endsWith("[[tiles]]\r\nid = \"c\"\r\n"));
        const auto hidden = patchSettings(more, "navigator", {{"hidden", QStringList{"c", "b"}}});
        QVERIFY(hidden.startsWith(more));
        QVERIFY(hidden.endsWith("[navigator]\r\nhidden = [\"c\", \"b\"]\r\n"));
        QCOMPARE(patchSettings({}, "window", {{"auto_reconnect", true}}),
                 "[window]\nauto_reconnect = true\n");
    }

    void quotedNamesAndValues() {
        const QByteArray source = "[workspaces]\n  '雪=🐑.#' = [\n'one#',\n'二',\n] # entries\n";
        const auto edited = patchSettings(source, "workspaces",
                                          {{"雪=🐑.#", QStringList{"x"}}, {"A.\"B\\", QStringList{}}});
        QCOMPARE(edited, "[workspaces]\n\"A.\\\"B\\\\\" = []\n  '雪=🐑.#' = [\"x\"] # entries\n");
        QCOMPARE(patchSettings("[clipboard]\nmode='x'", "clipboard",
                               {{"mode", "one\"\\\t\r\n# [window] 🐑"}}),
                 "[clipboard]\nmode=\"one\\\"\\\\\\t\\r\\n# [window] 🐑\"");
    }

    void preservesMissingAndUnchangedValues() {
        const QByteArray source = "[window]\nsize = 1_024\n[navigator]\nhidden=['x', # keep\n 'y']";
        QCOMPARE(patchSettings(source, "window", {{"size", 1024}, {"extra", QVariant{}}}), source);
        QCOMPARE(patchSettings(source, "navigator", {{"hidden", QStringList{"x", "y"}}}), source);
        QCOMPARE(patchSettings(source, "clipboard", {{"mode", QVariant{}}}), source);
    }

    void keepsCommentsInsideChangedLists() {
        const QByteArray source = "[navigator]\r\nhidden = [ # before\r\n"
                                  "  'a#one', # 🐑\r\n  '''# two\r\n# three''',\r\n] # after\r\n";
        for (const QVariant &change : {QVariant(QStringList{"b"}), QVariant{}}) {
            const auto edited = patchSettings(source, "navigator", {{"hidden", change}});
            QVERIFY(edited.contains("# before\r\n"));
            QVERIFY(edited.contains("# 🐑\r\n"));
            QVERIFY(edited.contains("# after\r\n"));
            QVERIFY(!edited.contains("#one") && !edited.contains("# two") && !edited.contains("# three"));
            QCOMPARE(edited.contains("hidden"), change.isValid());
            QCOMPARE(patchSettings(edited, "navigator", {{"hidden", change}}), edited);
        }
    }

    void addsImplicitParentSeparately() {
        const QByteArray source = "[cotal.agent_tiles]\n'desk.agent' = 'x'\n";
        const auto edited = patchSettings(source, "cotal", {{"enabled", true}});
        QVERIFY(edited.startsWith(source));
        QVERIFY(edited.endsWith("[cotal]\nenabled = true\n"));
        QCOMPARE(patchSettings(edited, "cotal", {{"enabled", false}}),
                 source + "\n[cotal]\nenabled = false\n");
    }

    void agentAssignmentsUseExactKeys() {
        const QByteArray source = "[cotal]\r\nenabled=true # keep\r\n";
        QByteArray withAgent;
        QVERIFY_THROWS_NO_EXCEPTION(withAgent = patchSettings(source, "cotal.agent_tiles", {{"Part.\"1", "x"}}));
        QCOMPARE(withAgent, source + "\r\n[cotal.agent_tiles]\r\n\"Part.\\\"1\" = \"x\"\r\n");
        const auto changed = patchSettings(withAgent + "# next\r\n", "cotal.agent_tiles", {{"Part.\"1", "y"}});
        QVERIFY(changed.endsWith("\"Part.\\\"1\" = \"y\"\r\n# next\r\n"));
        QCOMPARE(patchSettings(changed, "cotal.agent_tiles", {{"Part.\"1", QVariant{}}}),
                 source + "\r\n[cotal.agent_tiles]\r\n# next\r\n");
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings("[cotal]\nagent_tiles={}\n", "cotal.agent_tiles", {{"A", "x"}}));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings(source, "cotal.other", {{"A", "x"}}));
    }

    void handlesEmptyHeaderAndList() {
        QCOMPARE(patchSettings("\xef\xbb\xbf[window] # end", "window", {{"x", 0}}),
                 "\xef\xbb\xbf[window] # end\nx = 0\n");
        QCOMPARE(patchSettings("[navigator]\nhidden=[]", "navigator", {{"hidden", QStringList{"a"}}}),
                 "[navigator]\nhidden=[\"a\"]");
        QCOMPARE(patchSettings("[window]\nx=1", "window", {{"x", QVariant{}}, {"y", true}}),
                 "[window]\ny = true\n");
    }

    void rejectsAmbiguousTile() {
        const QByteArray duplicate = "[[tiles]]\nid='a'\n[[tiles]]\nid='a'\n";
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings(duplicate, "tiles", {{"label", "X"}}, "a"));
        const QByteArray tile = "[[tiles]]\nid='a'\n";
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings(tile, "tiles", {{"label", "X"}}, "b"));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings(tile, "tiles", {{"id", "c"}}, "b"));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings(tile, "tiles", {{"id", QVariant{}}}, "a"));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings(tile, "tiles", {{"id", "b"}}, "a"));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings(tile, "tiles", {{"label", "X"}}));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings("tiles=[{id='a'}]", "tiles", {{"label", "X"}}, "a"));
    }

    void rejectsUnsafeEdit() {
        const QVariantMap changes{{"mode", "off"}};
        for (const auto text : {"[clipboard", "clipboard = {mode='x'}", "clipboard.mode='x'",
                                "[[clipboard]]", "[clipboard.mode]\nunknown=1", "clipboard=1"})
            QVERIFY_THROWS_EXCEPTION(QString, patchSettings(text, "clipboard", changes));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings("", "window]\n[x", changes));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings("", "window", {{"x", 1.5}}));
        QVERIFY_THROWS_EXCEPTION(QString, patchSettings("", "window", {{"x", QString(QChar(0xd800))}}));
    }
};
QTEST_GUILESS_MAIN(SettingsIOTest)
#include "settings_io_test.moc"
