#ifndef SHEPRDR_RDP_H
#define SHEPRDR_RDP_H

#include "sheprdr_frame.h"
#include "sheprdr_media.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SheprdrRDPSession SheprdrRDPSession;

typedef struct {
    // Interleaved signed PCM16, borrowed for this callback only. A NULL sample
    // pointer signals transport exit. Keep context alive until destroy returns.
    void (*receive)(void *context, const int16_t *samples, size_t count, uint32_t rate, uint16_t channels);
    void *context;
} SheprdrRDPAudio;

typedef struct {
    const char *host;
    uint16_t port;
    uint16_t width;
    uint16_t height;
    uint64_t generation;
    const char *username;
    const char *password;
    const char *certificate_sha256;
    bool dynamic_resolution;
    SheprdrRDPAudio audio;
    // Use the same media session for both inputs on one desktop. A NULL field
    // omits that channel. Keep the media session alive until destroy returns.
    SheprdrMediaSession *microphone;
    SheprdrMediaSession *camera;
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

typedef struct {
    const char *message;
    const char *category;
} SheprdrRDPError;

typedef struct {
    // Set only after verification rejected the certificate and the worker finished.
    // The fingerprint belongs to the session and is offered only on first use.
    const char *first_use_sha256;
    bool certificate_changed;
    bool certificate_outside_validity;
} SheprdrRDPCertificateFailure;

// Start copies the options and connects on a transport worker.
SheprdrRDPSession *sheprdr_rdp_start(const SheprdrRDPOptions *options);
// Always require an explicit certificate pin and omit the clipboard channel.
SheprdrRDPSession *sheprdr_rdp_start_tile(const SheprdrRDPOptions *options);
// Stamp the start of a capture callback before conversion or scheduling work.
uint64_t sheprdr_rdp_clock_ms(void);
bool sheprdr_rdp_submit_microphone(SheprdrRDPSession *session, uint64_t capture,
                                   const int16_t *samples, size_t count, uint64_t recorded_ms);
// Call once off the UI thread after submitting final releases, before stop.
// Waits at most 250 ms for the transport worker, not for a server reply.
bool sheprdr_rdp_finish_input(SheprdrRDPSession *session);
// Revoke queued input and clipboard access without waiting for the worker.
// The owner must still call Stop or Destroy off the UI thread.
void sheprdr_rdp_begin_stop(SheprdrRDPSession *session);
// Stop cancels the worker and waits for teardown. Call it off the UI
// thread. The owner serializes Stop and Destroy.
void sheprdr_rdp_stop(SheprdrRDPSession *session);
// Drain microphone callbacks before destroying the session. Even a rejected
// submit reads the session to check its state.
void sheprdr_rdp_destroy(SheprdrRDPSession *session);
SheprdrRDPStatus sheprdr_rdp_status(const SheprdrRDPSession *session);
// Both strings belong to FreeRDP, independently of the lifetime of the session.
SheprdrRDPError sheprdr_rdp_error(uint32_t protocol_error);
SheprdrRDPCertificateFailure sheprdr_rdp_certificate_failure(const SheprdrRDPSession *session);
// Coalesces requests on the transport worker. Acceptance does not imply that
// the server supports or will honor the requested resolution.
bool sheprdr_rdp_request_resize(SheprdrRDPSession *session, uint64_t generation,
                                uint32_t width, uint32_t height);
SheprdrFrameActivity sheprdr_rdp_frame_activity(SheprdrRDPSession *session);
SheprdrFrame *sheprdr_rdp_snapshot(SheprdrRDPSession *session, uint64_t after_revision);

bool sheprdr_rdp_key(SheprdrRDPSession *session, uint32_t scan_code, bool down, bool repeat);
bool sheprdr_rdp_virtual_key(SheprdrRDPSession *session, uint32_t key, bool extended,
                             bool down, bool repeat);
bool sheprdr_rdp_pointer(SheprdrRDPSession *session, uint16_t flags, uint16_t x, uint16_t y);
bool sheprdr_rdp_sync_keys(SheprdrRDPSession *session, uint32_t toggles);

typedef enum { SHEPRDR_PASTE_FAILED, SHEPRDR_PASTE_WAITING, SHEPRDR_PASTE_ACCEPTED } SheprdrPasteResult;
#define SHEPRDR_RDP_CLIPBOARD_TEXT 13u
#define SHEPRDR_RDP_CLIPBOARD_DIB 8u
#define SHEPRDR_RDP_CLIPBOARD_PNG 0xc001u
typedef struct {
    uint8_t *data;
    size_t size;
    uint32_t format;
} SheprdrRDPClipboardData;

// A connected clipboard can still be waiting for a previous offer's acknowledgement.
bool sheprdr_rdp_clipboard_connected(SheprdrRDPSession *session);
bool sheprdr_rdp_clipboard_ready(SheprdrRDPSession *session);
void sheprdr_rdp_set_clipboard_active(SheprdrRDPSession *session, bool active);
// Takes ownership of one received payload. The caller must free non-NULL data.
SheprdrRDPClipboardData sheprdr_rdp_take_clipboard(SheprdrRDPSession *session);
bool sheprdr_rdp_sync_text(SheprdrRDPSession *session, const uint8_t *utf16le, size_t size);
bool sheprdr_rdp_offer_text(SheprdrRDPSession *session, const uint8_t *utf16le, size_t size);
bool sheprdr_rdp_offer_image(SheprdrRDPSession *session, const uint8_t *png, size_t png_size,
                             const uint8_t *dib, size_t dib_size, bool explicit_offer);
SheprdrPasteResult sheprdr_rdp_paste_result(SheprdrRDPSession *session);
void sheprdr_rdp_cancel_paste(SheprdrRDPSession *session);
bool sheprdr_rdp_paste_keys(SheprdrRDPSession *session, bool shift);
bool sheprdr_rdp_paste_data_sent(SheprdrRDPSession *session);

#ifdef __cplusplus
}
#endif
#endif
