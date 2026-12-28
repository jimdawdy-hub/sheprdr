#include "rdp_peer.h"
#include <freerdp/freerdp.h>
#include <freerdp/peer.h>
#include <freerdp/crypto/certificate.h>
#include <freerdp/crypto/privatekey.h>
#include <winpr/synch.h>
#include <chrono>
#include <freerdp/channels/cliprdr.h>
#include <freerdp/channels/wtsvc.h>
#include <QtEndian>

static QByteArray word(quint32 value) {
    value = qToLittleEndian(value);
    return QByteArray(reinterpret_cast<const char *>(&value), 4);
}

static BOOL clip(freerdp_peer *peer, quint16 type, const QByteArray &body = {}, quint16 flags = 0) {
    auto packet = word(type | (quint32(flags) << 16)) + word(body.size()) + body;
    return peer->SendChannelData(peer, WTSChannelGetId(peer, "cliprdr"),
                                 reinterpret_cast<const BYTE *>(packet.constData()), packet.size());
}

static BOOL receive(freerdp_peer *peer, UINT16 id, const BYTE *data, size_t n, UINT32, size_t total) {
    auto &server = *static_cast<RdpPeer *>(peer->ContextExtra);
    if (id != WTSChannelGetId(peer, "cliprdr") || n < 8 || n != total) return TRUE;
    QMutexLocker lock(&server.clipboardLock);
    switch (qFromLittleEndian<quint16>(data)) {
    case CB_CLIP_CAPS:
        server.clipboard = true;
        break;
    case CB_FORMAT_LIST:
        if (n >= 12) {
            server.format = qFromLittleEndian<quint32>(data + 8);
            server.acknowledge = true;
            ++server.offers;
        }
        break;
    case CB_FORMAT_DATA_RESPONSE:
        server.incoming = QByteArray(reinterpret_cast<const char *>(data + 8), n - 8);
        ++server.transfers;
        break;
    case CB_FORMAT_DATA_REQUEST:
        ++server.requests;
        return clip(peer, CB_FORMAT_DATA_RESPONSE, server.outgoing, CB_RESPONSE_OK);
    }
    return TRUE;
}

static bool pollClipboard(freerdp_peer *peer, RdpPeer &server) {
    QMutexLocker lock(&server.clipboardLock);
    if (server.acknowledge && !server.holdAck) {
        server.acknowledge = false;
        return clip(peer, CB_FORMAT_LIST_RESPONSE, {}, CB_RESPONSE_OK) &&
               clip(peer, CB_FORMAT_DATA_REQUEST, word(server.format));
    }
    if (server.announce.exchange(false))
        return clip(peer, CB_FORMAT_LIST, word(server.format) + QByteArray(2, 0));
    return true;
}

using namespace std::chrono_literals;

RdpPeer::RdpPeer() {
    if (!listen(QHostAddress::LocalHost, 0)) qFatal("Cannot listen on loopback");
}

RdpPeer::~RdpPeer() = default;

static RdpPeer &owner(rdpInput *input) {
    return *static_cast<RdpPeer *>(input->context->peer->ContextExtra);
}

static BOOL keyboard(rdpInput *input, UINT16 flags, UINT8 code) {
    auto &server = owner(input);
    server.lastKey = code | (flags & KBD_FLAGS_EXTENDED);
    if (flags & KBD_FLAGS_RELEASE) {
        ++server.keyUps[code];
        ++server.releases;
    } else ++server.presses;
    return TRUE;
}

static BOOL mouse(rdpInput *input, UINT16 flags, UINT16 x, UINT16 y) {
    auto &server = owner(input);
    if (flags & PTR_FLAGS_HWHEEL) server.wheel = flags & WheelRotationMask;
    if ((flags & PTR_FLAGS_BUTTON1) && !(flags & PTR_FLAGS_DOWN)) ++server.buttonUps;
    if ((flags & PTR_FLAGS_BUTTON1) && (flags & PTR_FLAGS_DOWN)) {
        server.x = x;
        server.y = y;
        ++server.clicks;
    }
    return TRUE;
}

static bool paint(rdpContext *ctx, int frame) {
    std::array<UINT32, 64 * 64> pixels;
    pixels.fill(0xff2060c0u + (frame % 32));
    BITMAP_DATA data{};
    data.destRight = data.destBottom = 63;
    data.width = data.height = 64;
    data.bitsPerPixel = 32;
    data.bitmapLength = sizeof(pixels);
    data.bitmapDataStream = reinterpret_cast<BYTE *>(pixels.data());
    BITMAP_UPDATE update{1, &data, TRUE};
    return ctx->update->BitmapUpdate(ctx, &update);
}

void RdpPeer::incomingConnection(qintptr socket) {
    workers.emplace_back([this, socket, pem = identity.cert.toPem(), key = identity.key.toPem()]
                         (std::stop_token stop) {
        auto peer = freerdp_peer_new(int(socket));
        if (!peer || !freerdp_peer_context_new(peer)) qFatal("Cannot create RDP peer");
        peer->ContextExtra = this;
        peer->ReceiveChannelData = receive;
        peer->PostConnect = [](freerdp_peer *peer) -> BOOL {
            if (!WTSIsChannelJoinedByName(peer, "cliprdr")) return TRUE;
            auto caps = word(1) + word(CB_CAPSTYPE_GENERAL | (CB_CAPSTYPE_GENERAL_LEN << 16))
                        + word(CB_CAPS_VERSION_2) + word(CB_USE_LONG_FORMAT_NAMES);
            return clip(peer, CB_CLIP_CAPS, caps) && clip(peer, CB_MONITOR_READY);
        };
        auto ctx = peer->context;
        auto s = ctx->settings;
        if (!freerdp_settings_set_pointer_len(s, FreeRDP_RdpServerRsaKey, freerdp_key_new_from_pem(key.data()), 1) ||
            !freerdp_settings_set_pointer_len(s, FreeRDP_RdpServerCertificate, freerdp_certificate_new_from_pem(pem.data()), 1) ||
            !freerdp_settings_set_bool(s, FreeRDP_NlaSecurity, FALSE) ||
            !freerdp_settings_set_bool(s, FreeRDP_RdpSecurity, FALSE) ||
            !freerdp_settings_set_bool(s, FreeRDP_TlsSecurity, TRUE) ||
            !freerdp_settings_set_uint32(s, FreeRDP_ColorDepth, 32))
            qFatal("Cannot configure test peer");
        ctx->input->KeyboardEvent = keyboard;
        ctx->input->SynchronizeEvent = [](rdpInput *input, UINT32 flags) -> BOOL {
            owner(input).locks = int(flags);
            return TRUE;
        };
        ctx->input->MouseEvent = mouse;
        auto next = std::chrono::steady_clock::now();
        if (peer->Initialize(peer)) {
            while (!stop.stop_requested() && !drop) {
                HANDLE events[32];
                auto n = peer->GetEventHandles(peer, events, 32);
                if (!n || WaitForMultipleObjects(n, events, FALSE, 10) == WAIT_FAILED ||
                    !peer->CheckFileDescriptor(peer)) break;
                if (auto code = reason.exchange(0)) {
                    freerdp_set_error_info(ctx->rdp, code);
                    if (!freerdp_send_error_info(ctx->rdp)) qFatal("Cannot send disconnect reason");
                    break;
                }
                auto now = std::chrono::steady_clock::now();
                if (peer->activated && now >= next) {
                    if (!paint(ctx, ++frames) || !pollClipboard(peer, *this)) break;
                    next = std::max(now, next + 33333us);
                }
            }
        }
        peer->Disconnect(peer);
        freerdp_peer_context_free(peer);
        freerdp_peer_free(peer);
    });
}
