#ifndef SHEPRDR_RDP_CLIPBOARD_H
#define SHEPRDR_RDP_CLIPBOARD_H

#include "sheprdr_rdp.h"

#include <freerdp/client/cliprdr.h>
#include <pthread.h>

typedef struct {
    pthread_mutex_t lock;
    CliprdrClientContext *channel;
    BYTE *text;
    UINT32 size;
    BYTE *received;
    UINT32 received_size, received_format, requested_format, next_format;
    bool active, discard_response;
    bool ready, awaiting_ack, data_sent;
    SheprdrPasteResult result;
} RDPPasteboard;

void rdp_clipboard_attach(RDPPasteboard *board, CliprdrClientContext *channel);
void rdp_clipboard_detach(RDPPasteboard *board);
void rdp_clipboard_set_active(RDPPasteboard *board, bool active);
// Returns owned bytes for one completed remote transfer. The caller frees them.
BYTE *rdp_clipboard_take(RDPPasteboard *board, UINT32 *format, size_t *size);
bool rdp_clipboard_offer(RDPPasteboard *board, const BYTE *data, size_t size);
SheprdrPasteResult rdp_clipboard_result(RDPPasteboard *board);
void rdp_clipboard_cancel(RDPPasteboard *board);
#endif
