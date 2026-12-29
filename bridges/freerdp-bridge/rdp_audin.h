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
    uint64_t next_silence_ms;
    AudinReceive receive;
    void *receiver;
} RDPAudin;

UINT rdp_audin_register(PFREERDP_AUDIN_DEVICE_ENTRY_POINTS entry, RDPAudin *mic,
                        SheprdrMediaSession *session);
// Drain microphone input on arrival. Return the next worker timeout in ms.
DWORD rdp_audin_service(RDPAudin *mic, uint64_t now_ms);

#endif
