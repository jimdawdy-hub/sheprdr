#ifndef SHEPRDR_RDP_H
#define SHEPRDR_RDP_H

#include "sheprdr_frame.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SheprdrRDPSession SheprdrRDPSession;

typedef struct {
    const char *host;
    uint16_t port;
    uint16_t width;
    uint16_t height;
    uint64_t generation;
    const char *username;
    const char *password;
    const char *certificate_sha256;
} SheprdrRDPOptions;

typedef enum {
    SHEPRDR_RDP_CONNECTING,
    SHEPRDR_RDP_READY,
    SHEPRDR_RDP_STOPPED,
    SHEPRDR_RDP_FAILED,
} SheprdrRDPPhase;

typedef struct {
    SheprdrRDPPhase phase;
    uint32_t protocol_error;
} SheprdrRDPStatus;

// Start copies the options and connects on a transport worker.
SheprdrRDPSession *sheprdr_rdp_start(const SheprdrRDPOptions *options);
// Stop cancels the worker and waits for teardown. Call it off the UI
// thread. The owner serializes Stop and Destroy.
void sheprdr_rdp_stop(SheprdrRDPSession *session);
void sheprdr_rdp_destroy(SheprdrRDPSession *session);
SheprdrRDPStatus sheprdr_rdp_status(const SheprdrRDPSession *session);
SheprdrFrame *sheprdr_rdp_snapshot(SheprdrRDPSession *session, uint64_t after_revision);

bool sheprdr_rdp_key(SheprdrRDPSession *session, uint32_t scan_code, bool down, bool repeat);
bool sheprdr_rdp_virtual_key(SheprdrRDPSession *session, uint32_t key, bool extended,
                             bool down, bool repeat);
bool sheprdr_rdp_pointer(SheprdrRDPSession *session, uint16_t flags, uint16_t x, uint16_t y);
bool sheprdr_rdp_sync_keys(SheprdrRDPSession *session, uint32_t toggles);

#ifdef __cplusplus
}
#endif
#endif
