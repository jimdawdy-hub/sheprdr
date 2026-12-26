#include "rdp_clipboard.h"

#include <stdlib.h>
#include <string.h>
#include <winpr/user.h>

static void invalidate_receive(RDPPasteboard *board) {
    free(board->received);
    board->received = NULL;
    board->received_size = 0;
    board->received_format = 0;
    board->next_format = 0;
    // Data replies have no request ID. Drain an old reply before issuing the next request.
    board->discard_response = board->requested_format != 0;
}

void rdp_clipboard_set_active(RDPPasteboard *board, bool active) {
    pthread_mutex_lock(&board->lock);
    board->active = active;
    if (!active) invalidate_receive(board);
    pthread_mutex_unlock(&board->lock);
}

BYTE *rdp_clipboard_take(RDPPasteboard *board, UINT32 *format, size_t *size) {
    if (!format || !size) return NULL;
    pthread_mutex_lock(&board->lock);
    BYTE *bytes = board->received;
    *format = board->received_format;
    *size = board->received_size;
    board->received = NULL;
    board->received_size = board->received_format = 0;
    pthread_mutex_unlock(&board->lock);
    return bytes;
}

static bool valid_text(const BYTE *data, size_t size) {
    // One MiB of UTF-8 newlines can expand to four MiB of UTF-16LE CRLF.
    if (!data || size < 4 || size > 4 * 1024 * 1024 + 2 || size % 2 ||
        data[size - 1] || data[size - 2]) return false;
    bool needs_low = false;
    for (size_t i = 0; i < size - 2; i += 2) {
        const BYTE high = data[i + 1];
        if (!high && !data[i]) return false;
        if (needs_low != (high >= 0xdc && high <= 0xdf)) return false;
        needs_low = high >= 0xd8 && high <= 0xdb;
    }
    return !needs_low;
}

static void discard(RDPPasteboard *board) {
    free(board->text);
    board->text = NULL;
    board->size = 0;
    board->data_sent = false;
    board->result = SHEPRDR_PASTE_FAILED;
}

static RDPPasteboard *lock_channel(CliprdrClientContext *channel) {
    RDPPasteboard *board = channel->custom;
    if (!board) return NULL;
    pthread_mutex_lock(&board->lock);
    if (board->channel == channel) return board;
    pthread_mutex_unlock(&board->lock);
    return NULL;
}

static UINT monitor_ready(CliprdrClientContext *channel, const CLIPRDR_MONITOR_READY *event) {
    RDPPasteboard *board = lock_channel(channel);
    if (!board) return 0;
    CLIPRDR_GENERAL_CAPABILITY_SET general = {
        .capabilitySetType = CB_CAPSTYPE_GENERAL, .capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN,
        .version = CB_CAPS_VERSION_2, .generalFlags = CB_USE_LONG_FORMAT_NAMES
    };
    CLIPRDR_CAPABILITIES caps = {.cCapabilitiesSets = 1, .capabilitySets = (CLIPRDR_CAPABILITY_SET *)&general};
    const UINT rc = channel->ClientCapabilities(channel, &caps);
    board->ready = rc == 0;
    pthread_mutex_unlock(&board->lock);
    return rc;
}

static UINT request_next(RDPPasteboard *board) {
    if (!board->active || board->requested_format || !board->next_format) return 0;
    const CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = board->next_format};
    const UINT rc = board->channel->ClientFormatDataRequest(board->channel, &request);
    if (!rc) board->requested_format = board->next_format;
    board->next_format = 0;
    return rc;
}

static UINT server_formats(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST *event) {
    RDPPasteboard *board = lock_channel(channel);
    if (!board) return 0;
    const CLIPRDR_FORMAT_LIST_RESPONSE response = {.common.msgFlags = CB_RESPONSE_OK};
    discard(board);
    invalidate_receive(board);
    UINT rc = channel->ClientFormatListResponse(channel, &response);
    if (!rc && board->active && board->ready && event && event->formats) {
        for (UINT32 i = 0; i < event->numFormats; ++i) {
            if (event->formats[i].formatId != CF_UNICODETEXT) continue;
            board->next_format = CF_UNICODETEXT;
            rc = request_next(board);
            break;
        }
    }
    pthread_mutex_unlock(&board->lock);
    return rc;
}

static UINT receive_data(CliprdrClientContext *channel, const CLIPRDR_FORMAT_DATA_RESPONSE *response) {
    RDPPasteboard *board = lock_channel(channel);
    if (!board) return 0;
    UINT rc = 0;
    if (board->requested_format) {
        if (board->active && !board->discard_response && response && response->common.msgFlags == CB_RESPONSE_OK &&
            valid_text(response->requestedFormatData, response->common.dataLen)) {
            BYTE *copy = malloc(response->common.dataLen);
            if (copy) {
                memcpy(copy, response->requestedFormatData, response->common.dataLen);
                board->received = copy;
                board->received_size = response->common.dataLen;
                board->received_format = board->requested_format;
            }
        }
        board->requested_format = 0;
        board->discard_response = false;
        rc = request_next(board);
    }
    pthread_mutex_unlock(&board->lock);
    return rc;
}

static UINT format_ack(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST_RESPONSE *ack) {
    RDPPasteboard *board = lock_channel(channel);
    if (!board) return 0;
    if (board->awaiting_ack && board->text) {
        if (ack && ack->common.msgFlags == CB_RESPONSE_OK) board->result = SHEPRDR_PASTE_ACCEPTED;
        else discard(board);
    }
    board->awaiting_ack = false;
    pthread_mutex_unlock(&board->lock);
    return 0;
}

static UINT send_text(CliprdrClientContext *channel, const CLIPRDR_FORMAT_DATA_REQUEST *request) {
    RDPPasteboard *board = lock_channel(channel);
    if (!board) return 0;
    CLIPRDR_FORMAT_DATA_RESPONSE response = {.common.msgFlags = CB_RESPONSE_FAIL};
    if (board->text && request && request->requestedFormatId == CF_UNICODETEXT) {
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
    channel->ServerFormatDataResponse = receive_data;
    channel->ServerFormatDataRequest = send_text;
    pthread_mutex_unlock(&board->lock);
}

void rdp_clipboard_detach(RDPPasteboard *board) {
    pthread_mutex_lock(&board->lock);
    board->channel = NULL;
    board->ready = false;
    board->awaiting_ack = false;
    board->active = false;
    board->requested_format = 0;
    invalidate_receive(board);
    discard(board);
    pthread_mutex_unlock(&board->lock);
}

bool rdp_clipboard_offer(RDPPasteboard *board, const BYTE *data, size_t size) {
    if (!valid_text(data, size)) return false;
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
                invalidate_receive(board);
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
