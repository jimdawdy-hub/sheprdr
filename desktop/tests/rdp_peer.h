#pragma once
#include "fakes.h"
#include <QTcpServer>
#include <array>
#include <atomic>
#include <thread>
#include <vector>

// A real TLS and RDP endpoint with no access to a display or input device.
class RdpPeer : public QTcpServer {
public:
    TestIdentity identity;
    std::atomic_int presses{}, releases{}, lastKey{}, clicks{}, x{}, y{}, frames{};
    std::atomic_int buttonUps{};
    std::array<std::atomic_int, 256> keyUps{};
    std::atomic_int locks{-1}, wheel{};
    std::atomic_uint reason{};
    std::atomic_bool drop{};
    // Small, single-packet CLIPRDR transfers on the disposable peer.
    std::atomic_bool clipboard{}, holdAck{}, announce{};
    std::atomic_int offers{}, requests{}, transfers{};
    QMutex clipboardLock;
    quint32 format = 13;
    QByteArray outgoing, incoming;
    bool acknowledge = false;
    RdpPeer();
    ~RdpPeer() override;
    void incomingConnection(qintptr socket) override;
private:
    std::vector<std::jthread> workers;
};
