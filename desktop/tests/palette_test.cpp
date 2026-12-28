#include "palette.h"
#include <QInputMethodEvent>
#include <QLabel>
#include <QLineEdit>
#include <QPointer>
#include <QSignalSpy>
#include <QTest>
#include <QTreeWidget>

class PaletteTest : public QObject {
    Q_OBJECT

    static QStringList column(const QTreeWidget *results, int index = 0) {
        QStringList values;
        for (int i = 0; i < results->topLevelItemCount(); ++i)
            values << results->topLevelItem(i)->text(index);
        return values;
    }

private slots:
    void ranksTitlesDetailsAndAbbreviations() {
        Palette palette({{"Zulu Orange Ocean Mango", "", [] {}}, {"Studio", "zoom", [] {}},
                         {"Toggle Zoom", "", [] {}}, {"Zoom Desktop", "", [] {}},
                         {"Zoom", "", [] {}}, {"Reconnect All", "", [] {}}}, nullptr);
        palette.open();
        auto search = palette.findChild<QLineEdit *>();
        auto results = palette.findChild<QTreeWidget *>();
        QVERIFY(search && results);
        const auto original = column(results);
        QCOMPARE(original.size(), 6);
        search->setText("  ZOoM ");
        QCOMPARE(column(results), QStringList({"Zoom", "Zoom Desktop", "Toggle Zoom", "Studio",
                                                "Zulu Orange Ocean Mango"}));
        search->setText("rcall");
        QCOMPARE(column(results), QStringList{"Reconnect All"});
        search->setText("  \t ");
        QCOMPARE(column(results), original);
    }

    void combinesWordsAndKeepsTiesInOrder() {
        int chosen = 0;
        Palette palette({{"Édition", "Sunshine · studio.test", [&] { chosen = 1; }},
                         {"Édition", "RDP · archive.test", [&] { chosen = 2; }},
                         {"Édition", "RDP · studio.test", [&] { chosen = 3; }}}, nullptr);
        palette.open();
        auto search = palette.findChild<QLineEdit *>();
        auto results = palette.findChild<QTreeWidget *>();
        QVERIFY(search && results);
        QCOMPARE(search->accessibleName(), "Search commands");
        QCOMPARE(results->accessibleName(), "Matching commands");
        search->setText("  edition    ＲｄＰ ");
        QCOMPARE(column(results, 1), QStringList({"RDP · archive.test", "RDP · studio.test"}));
        QCOMPARE(results->topLevelItem(0)->data(0, Qt::AccessibleTextRole).toString(),
                 "Édition RDP · archive.test");
        search->setText("stdtst rdp");
        QCOMPARE(column(results, 1), QStringList{"RDP · studio.test"});
        QTest::keyClick(search, Qt::Key_Enter);
        QCOMPARE(chosen, 3);
        QCOMPARE(palette.result(), int(QDialog::Accepted));
    }

    void arrowsStayInSearchAndDismissBeforeRunning() {
        QStringList events;
        QList<PaletteCommand> commands;
        for (QString title : {"Grid", "Hero", "Split"})
            commands.append({title, "Layout", [&, title] { events << title; }});
        Palette palette(commands, nullptr);
        connect(&palette, &QDialog::finished, this, [&](int result) {
            QVERIFY(!palette.isVisible());
            QCOMPARE(result, int(QDialog::Accepted));
            events << "closed";
        });
        palette.open();
        auto search = palette.findChild<QLineEdit *>();
        auto results = palette.findChild<QTreeWidget *>();
        QVERIFY(search && results);
        QTRY_VERIFY(search->hasFocus());
        QCOMPARE(results->currentItem(), results->topLevelItem(0));
        QTest::keyClick(search, Qt::Key_Up);
        QCOMPARE(results->currentItem(), results->topLevelItem(0));
        for (int i = 0; i < 3; ++i) QTest::keyClick(search, Qt::Key_Down);
        QCOMPARE(results->currentItem(), results->topLevelItem(2));
        QTest::keyClick(search, Qt::Key_Up);
        QVERIFY(search->hasFocus());
        QVERIFY(events.isEmpty());
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(events, QStringList({"closed", "Hero"}));
    }

    void noMatchDoesNotRunAnOldSelection() {
        int runs = 0;
        Palette palette({{"Studio", "Sunshine", [&] { ++runs; }},
                         {"Copy Screenshot", "Clipboard", [&] { runs += 2; }}}, nullptr);
        palette.open();
        auto search = palette.findChild<QLineEdit *>();
        auto results = palette.findChild<QTreeWidget *>();
        auto empty = palette.findChild<QLabel *>("paletteEmpty");
        QVERIFY(search && results && empty);
        QTest::keyClick(search, Qt::Key_Down);
        QTest::keyClicks(search, "zzzzz");
        QCOMPARE(results->topLevelItemCount(), 0);
        QVERIFY(empty->isVisible());
        QTest::keyClick(search, Qt::Key_Return);
        QVERIFY(palette.isVisible());
        QCOMPARE(runs, 0);
        search->setText("cpysc");
        QVERIFY(!empty->isVisible());
        QCOMPARE(results->currentItem(), results->topLevelItem(0));
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(runs, 2);
    }

    void cancelsAndResetsWithoutRunning() {
        int runs = 0;
        Palette palette({{"Disconnect All", "Desktops", [&] { ++runs; }}}, nullptr);
        QSignalSpy rejected(&palette, &QDialog::rejected);
        palette.open();
        auto search = palette.findChild<QLineEdit *>();
        QVERIFY(search);
        search->setText("disconnect");
        QTest::keyClick(search, Qt::Key_Escape);
        QVERIFY(!palette.isVisible());
        QVERIFY(!palette.property("dismissedByFocusLoss").toBool());
        QCOMPARE(rejected.count(), 1);
        palette.open();
        QVERIFY(search->text().isEmpty());
        QEvent deactivate(QEvent::WindowDeactivate);
        QApplication::sendEvent(&palette, &deactivate);
        QVERIFY(!palette.isVisible());
        QVERIFY(palette.property("dismissedByFocusLoss").toBool());
        QCOMPARE(rejected.count(), 2);
        QCOMPARE(runs, 0);
    }

    void modifiedAndComposingReturnDoNotRun() {
        int runs = 0;
        Palette palette({{"Disconnect All", "Desktops", [&] { ++runs; }}}, nullptr);
        palette.open();
        auto search = palette.findChild<QLineEdit *>();
        QVERIFY(search);
        QTest::keyClick(search, Qt::Key_Return, Qt::ControlModifier);
        QInputMethodEvent composing("字", {});
        QApplication::sendEvent(search, &composing);
        QTest::keyClick(search, Qt::Key_Return);
        QCOMPARE(runs, 0);
        QVERIFY(palette.isVisible());
    }

    void singleClickRunsTheFilteredRowOnce() {
        int chosen = 0;
        QPointer<Palette> palette = new Palette({{"Grid", "Layout", [&] { ++chosen; }},
                                                 {"Zoom", "View", [&] { chosen += 2; }},
                                                 {"Hero", "Layout", [&] { chosen += 3; }}}, nullptr);
        palette->setAttribute(Qt::WA_DeleteOnClose);
        palette->open();
        auto search = palette->findChild<QLineEdit *>();
        auto results = palette->findChild<QTreeWidget *>();
        QVERIFY(search && results);
        search->setText("layout");
        QTRY_VERIFY(results->isVisible());
        QCOMPARE(results->topLevelItemCount(), 2);
        const auto point = results->visualItemRect(results->topLevelItem(1)).center();
        QTest::mouseClick(results->viewport(), Qt::LeftButton, {}, point);
        QCOMPARE(chosen, 3);
        QTRY_VERIFY(palette.isNull());
    }
};
QTEST_MAIN(PaletteTest)
#include "palette_test.moc"
