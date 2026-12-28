#ifndef SHEPRDR_RDP_AUDIN_H
#define SHEPRDR_RDP_AUDIN_H

#include <freerdp/client/audin.h>
#include "sheprdr_media.h"

// One zero-initialized device per RDP context. Terminate the plugin before
// destroying the media session. Serialize channel callbacks and send on the
// transport thread. The capture thread submits packets with its saved ID.
typedef struct {
    IAudinDevice device;
    SheprdrMediaSession *session;
    AUDIO_FORMAT format;
    UINT32 frames;
    uint64_t open;
    AudinReceive receive;
    void *receiver;
} RDPAudin;

typedef struct {
    uint64_t capture;
    uint32_t rate, frames;
} RDPAudinSource;

UINT rdp_audin_register(PFREERDP_AUDIN_DEVICE_ENTRY_POINTS entry, RDPAudin *mic,
                        SheprdrMediaSession *session);
// Read on the channel thread. Start a source only for a new nonzero capture.
RDPAudinSource rdp_audin_source(const RDPAudin *mic);
UINT rdp_audin_send(RDPAudin *mic, uint64_t now_ms);

#endif
