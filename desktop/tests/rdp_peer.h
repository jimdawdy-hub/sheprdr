#pragma once
#include "fakes.h"
#include <QTcpServer>
#include <atomic>
#include <thread>
#include <vector>

// A real TLS and RDP endpoint with no access to a display or input device.
class RdpPeer : public QTcpServer {
public:
    TestIdentity identity;
    std::atomic_int presses{}, releases{}, lastKey{}, clicks{}, x{}, y{}, frames{};
    std::atomic_int buttonUps{};
    std::atomic_int locks{-1}, wheel{};
    std::atomic_bool drop{};
    RdpPeer();
    ~RdpPeer() override;
    void incomingConnection(qintptr socket) override;
private:
    std::vector<std::jthread> workers;
};
