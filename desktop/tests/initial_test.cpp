#include "tile.h"
#include "fakes.h"
#include <QPushButton>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTest>

// Exercise the first two handshakes in a fresh process. Hold the first
// server's response so both transport workers would initialize together.
class InitialTest : public QObject {
    Q_OBJECT
private slots:
    void simultaneousConnections() {
        QTcpServer first, second;
        QVERIFY(first.listen(QHostAddress::LocalHost));
        QVERIFY(second.listen(QHostAddress::LocalHost));
        Profile p;
        p.host = first.serverAddress().toString();
        p.size = QSize(800, 600);
        p.port = first.serverPort();
        MemoryStore store;
        Tile left(p, store);
        p.port = second.serverPort();
        Tile right(p, store);
        left.findChild<QPushButton *>("connection")->click();
        QTRY_VERIFY(first.hasPendingConnections());
        auto pending = first.nextPendingConnection();
        right.findChild<QPushButton *>("connection")->click();
        QTest::qWait(300);
        const bool raced = second.hasPendingConnections();
        first.close();
        pending->abort();
        QTRY_VERIFY(second.hasPendingConnections());
        second.nextPendingConnection()->abort();
        second.close();
        QVERIFY(!raced);
    }
};
QTEST_MAIN(InitialTest)
#include "initial_test.moc"
