#include "discovery.h"
#include "sunshine.h"
#include "sunshine_http.h"
#include <QCoreApplication>
#include <QThread>
#include <QDeadlineTimer>
#include <QHostAddress>
#include <QNetworkProxy>
#include <QProcess>
#include <QSet>
#include <QTcpSocket>

// Avahi parsable records give the service, resolved host, address and port.
// Use the address for the connection and the host only as an editable label.
QList<Profile> announcements(const QByteArray &data) {
    QList<Profile> result;
    QSet<QString> seen;
    for (const auto &line : data.split('\n')) {
        const auto parts = line.split(';');
        if (parts.size() < 9 || parts[0] != "=") continue;
        bool sunshine = parts[4] == "_nvstream._tcp";
        if (!sunshine && parts[4] != "_rdp._tcp") continue;
        auto port = parts[8].toUShort();
        auto ip = QHostAddress(QString::fromUtf8(parts[7]));
        if (!port || ip.isNull() || ip.isMulticast() || ip.isLinkLocal() ||
            (sunshine && port != 47989)) continue;
        Profile p;
        p.host = ip.toString();
        p.port = port;
        p.label = QString::fromUtf8(parts[6]);
        if (sunshine) p.app = "Desktop";
        auto key = p.host + "/" + QString::number(port) + "/" + p.app;
        if (seen.contains(key)) continue;
        seen.insert(key);
        result << p;
    }
    return result;
}

void startDiscovery(QThread *worker) {
    worker->setParent(qApp);
    QObject::connect(worker, &QThread::finished, worker, &QObject::deleteLater);
    QObject::connect(qApp, &QCoreApplication::aboutToQuit, worker, [worker] {
        worker->requestInterruption();
        // Network probes have a three-second deadline. Keep the application
        // alive while the worker tears down its sockets and process.
        worker->wait(4000);
    });
    worker->start();
}

QList<Profile> scanDesktops() {
    QByteArray data;
    for (auto service : {"_rdp._tcp", "_nvstream._tcp"}) {
        if (QThread::currentThread()->isInterruptionRequested()) return {};
        QProcess browser;
        browser.setStandardErrorFile(QProcess::nullDevice());
        browser.start("/usr/bin/avahi-browse", {"-rtpkl", service});
        if (!browser.waitForStarted(1000))
            throw QString("Install avahi-browse for Scan, or enter an address.");
        QDeadlineTimer deadline(5000);
        while (browser.state() != QProcess::NotRunning && !deadline.hasExpired()) {
            browser.waitForReadyRead(100);
            data += browser.readAllStandardOutput();
            if (data.size() > 256 * 1024 || QThread::currentThread()->isInterruptionRequested()) break;
        }
        if (browser.state() != QProcess::NotRunning) {
            browser.kill();
            browser.waitForFinished(500);
            throw QString("Discovery stopped. Try a smaller network or enter the address.");
        }
        if (browser.exitStatus() != QProcess::NormalExit || browser.exitCode())
            throw QString("Check the Avahi service or enter the address manually.");
    }
    return announcements(data);
}

QString testDesktop(const QString &host, quint16 port, bool sunshine) {
    if (host.isEmpty() || host.size() > 255 || host.contains(QChar::Null))
        throw QString("Enter a desktop address first.");
    if (sunshine) {
        Pairing empty;
        serverInfo(SunshineHttp{host, port, empty, {}, false}.get("serverinfo", {}, 3));
        return "Sunshine responded. Pair when you connect.";
    }
    // Stop after the same X.224 negotiation as DiscoveryRDPProbe. Do not
    // approve a certificate, start a session or look up saved credentials.
    QTcpSocket socket;
    socket.setProxy(QNetworkProxy::NoProxy);
    socket.connectToHost(host, port);
    QDeadlineTimer deadline(3000);
    if (!socket.waitForConnected(3000)) throw QString("Could not reach the RDP address and port.");
    socket.write(QByteArray::fromHex("030000130ee000000000000100080003000000"));
    socket.setReadBufferSize(19);
    while (socket.bytesAvailable() < 19 && !deadline.hasExpired() &&
           !QThread::currentThread()->isInterruptionRequested()) {
        if (!socket.waitForReadyRead(qMin(100, int(deadline.remainingTime()))) &&
            socket.error() != QAbstractSocket::SocketTimeoutError) break;
    }
    auto reply = socket.read(19);
    if (reply.size() != 19 || !reply.startsWith(QByteArray::fromHex("030000130ed00000")) ||
        reply[10] || reply[13] != 8 || reply[14] || reply[16] || reply[17] || reply[18])
        throw QString("No recognizable RDP reply. Check the address and port.");
    if (reply[11] != 2 || (reply[15] != 1 && reply[15] != 2))
        throw QString("RDP did not accept TLS or NLA. Check the server settings.");
    return "RDP responded. Verify the certificate when connecting.";
}
