#include "rdp_clipboard.h"

#include <stdlib.h>
#include <string.h>
#include <winpr/user.h>

static void discard(RDPPasteboard *board) {
    free(board->text);
    board->text = NULL;
    board->size = 0;
    board->data_sent = false;
    board->result = SHEPRDR_PASTE_FAILED;
}

static UINT monitor_ready(CliprdrClientContext *channel, const CLIPRDR_MONITOR_READY *event) {
    RDPPasteboard *board = channel->custom;
    CLIPRDR_GENERAL_CAPABILITY_SET general = {
        .capabilitySetType = CB_CAPSTYPE_GENERAL, .capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN,
        .version = CB_CAPS_VERSION_2, .generalFlags = CB_USE_LONG_FORMAT_NAMES
    };
    CLIPRDR_CAPABILITIES caps = {.cCapabilitiesSets = 1, .capabilitySets = (CLIPRDR_CAPABILITY_SET *)&general};
    pthread_mutex_lock(&board->lock);
    const UINT rc = channel->ClientCapabilities(channel, &caps);
    board->ready = rc == 0;
    pthread_mutex_unlock(&board->lock);
    return rc;
}

static UINT server_formats(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST *event) {
    RDPPasteboard *board = channel->custom;
    pthread_mutex_lock(&board->lock);
    discard(board);
    pthread_mutex_unlock(&board->lock);
    const CLIPRDR_FORMAT_LIST_RESPONSE response = {.common.msgFlags = CB_RESPONSE_OK};
    return channel->ClientFormatListResponse(channel, &response);
}

static UINT format_ack(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST_RESPONSE *ack) {
    RDPPasteboard *board = channel->custom;
    pthread_mutex_lock(&board->lock);
    if (board->awaiting_ack && board->text) {
        if (ack->common.msgFlags == CB_RESPONSE_OK) board->result = SHEPRDR_PASTE_ACCEPTED;
        else discard(board);
    }
    board->awaiting_ack = false;
    pthread_mutex_unlock(&board->lock);
    return 0;
}

static UINT send_text(CliprdrClientContext *channel, const CLIPRDR_FORMAT_DATA_REQUEST *request) {
    RDPPasteboard *board = channel->custom;
    pthread_mutex_lock(&board->lock);
    CLIPRDR_FORMAT_DATA_RESPONSE response = {.common.msgFlags = CB_RESPONSE_FAIL};
    if (board->text && request->requestedFormatId == CF_UNICODETEXT) {
        response.common.msgFlags = CB_RESPONSE_OK;
        response.common.dataLen = board->size;
        response.requestedFormatData = board->text;
    }
    const UINT rc = channel->ClientFormatDataResponse(channel, &response);
    if (rc == 0 && response.common.msgFlags == CB_RESPONSE_OK) board->data_sent = true;
    pthread_mutex_unlock(&board->lock);
    return rc;
}

void rdp_clipboard_attach(RDPPasteboard *board, CliprdrClientContext *channel) {
    pthread_mutex_lock(&board->lock);
    board->channel = channel;
    channel->custom = board;
    channel->MonitorReady = monitor_ready;
    channel->ServerFormatList = server_formats;
    channel->ServerFormatListResponse = format_ack;
    channel->ServerFormatDataRequest = send_text;
    pthread_mutex_unlock(&board->lock);
}

void rdp_clipboard_detach(RDPPasteboard *board) {
    pthread_mutex_lock(&board->lock);
    board->channel = NULL;
    board->ready = false;
    board->awaiting_ack = false;
    discard(board);
    pthread_mutex_unlock(&board->lock);
}

bool rdp_clipboard_offer(RDPPasteboard *board, const BYTE *data, size_t size) {
    // One MiB of UTF-8 newlines can expand to four MiB of UTF-16LE CRLF.
    if (!data || size < 4 || size > 4 * 1024 * 1024 + 2 || size % 2 || data[size - 1] || data[size - 2]) return false;
    pthread_mutex_lock(&board->lock);
    bool offered = false;
    if (board->ready && board->channel && !board->awaiting_ack) {
        BYTE *copy = malloc(size);
        if (copy) {
            memcpy(copy, data, size);
            discard(board);
            board->text = copy;
            board->size = (UINT32)size;
            CLIPRDR_FORMAT format = {.formatId = CF_UNICODETEXT};
            const CLIPRDR_FORMAT_LIST list = {.numFormats = 1, .formats = &format};
            offered = board->channel->ClientFormatList(board->channel, &list) == 0;
            if (offered) {
                board->awaiting_ack = true;
                board->result = SHEPRDR_PASTE_WAITING;
            } else discard(board);
        }
    }
    pthread_mutex_unlock(&board->lock);
    return offered;
}

SheprdrPasteResult rdp_clipboard_result(RDPPasteboard *board) {
    pthread_mutex_lock(&board->lock);
    const SheprdrPasteResult result = board->result;
    pthread_mutex_unlock(&board->lock);
    return result;
}

void rdp_clipboard_cancel(RDPPasteboard *board) {
    pthread_mutex_lock(&board->lock);
    // A format-list reply has no ID. Drain an outstanding reply before another offer.
    discard(board);
    pthread_mutex_unlock(&board->lock);
}
