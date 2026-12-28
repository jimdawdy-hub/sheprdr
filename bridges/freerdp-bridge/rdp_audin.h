#ifndef SHEPRDR_RDP_AUDIN_H
#define SHEPRDR_RDP_AUDIN_H

#include <freerdp/client/audin.h>
#include "sheprdr_media.h"

// Owned by one RDP context. Serialize channel callbacks and send on the transport
// thread. The capture thread only calls sheprdr_media_submit with its saved ID.
typedef struct {
    IAudinDevice device;
    SheprdrMediaSession *session;
    AUDIO_FORMAT format;
    UINT32 frames;
    uint64_t open;
    AudinReceive receive;
    void *receiver;
} RDPAudin;

UINT rdp_audin_register(PFREERDP_AUDIN_DEVICE_ENTRY_POINTS entry, RDPAudin *mic,
                        SheprdrMediaSession *session);
UINT rdp_audin_send(RDPAudin *mic, uint64_t now_ms);

#endif
