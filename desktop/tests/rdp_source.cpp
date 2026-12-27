#include "rdp_peer.h"
#include <QCoreApplication>
#include <QFile>
#include <QTextStream>

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    if (!QFile::exists("/run/sheprdr-test")) return 1;
    RdpPeer peer;
    QTextStream(stdout) << peer.serverPort() << ' ' << peer.identity.pin() << Qt::endl;
    return app.exec();
}
