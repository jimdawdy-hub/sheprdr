#ifndef SHEPRDR_RDP_CLIPBOARD_H
#define SHEPRDR_RDP_CLIPBOARD_H

#include "sheprdr_rdp.h"

#include <freerdp/client/cliprdr.h>
#include <pthread.h>
#include <stdatomic.h>

// Registered PNG format IDs vary by peer. Use one local ID in both directions.
#define RDP_CLIPBOARD_PNG SHEPRDR_RDP_CLIPBOARD_PNG

typedef struct {
    pthread_mutex_t lock;
    const atomic_bool *stopping; // Owned by the session until all callbacks finish.
    CliprdrClientContext *channel;
    BYTE *data, *png;  // UTF-16LE text, or a DIB paired with its PNG
    UINT32 size, png_size;
    BYTE *received;
    UINT32 received_size, received_format, requested_format, next_format;
    bool active, discard_response, fallback_dib;
    bool ready, awaiting_ack, data_sent, sync_offer;
    SheprdrPasteResult result;
} RDPPasteboard;

void rdp_clipboard_attach(RDPPasteboard *board, CliprdrClientContext *channel);
void rdp_clipboard_detach(RDPPasteboard *board);
void rdp_clipboard_set_active(RDPPasteboard *board, bool active);
// Returns owned bytes for one completed remote transfer. The caller frees them.
BYTE *rdp_clipboard_take(RDPPasteboard *board, UINT32 *format, size_t *size);
bool rdp_clipboard_offer(RDPPasteboard *board, const BYTE *data, size_t size);
bool rdp_clipboard_sync_text(RDPPasteboard *board, const BYTE *data, size_t size);
bool rdp_clipboard_offer_image(RDPPasteboard *board, const BYTE *png, size_t png_size,
                               const BYTE *dib, size_t dib_size, bool paste);
SheprdrPasteResult rdp_clipboard_result(RDPPasteboard *board);
void rdp_clipboard_cancel(RDPPasteboard *board);
#endif
