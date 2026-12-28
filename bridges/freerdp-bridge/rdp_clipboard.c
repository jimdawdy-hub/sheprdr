#include "rdp_clipboard.h"

#include <stdlib.h>
#include <string.h>
#include <winpr/endian.h>
#include <winpr/user.h>

static void discard(RDPPasteboard *board);

static void invalidate_receive(RDPPasteboard *board) {
    free(board->received);
    board->received = NULL;
    board->received_size = 0;
    board->received_format = 0;
    board->next_format = 0;
    board->fallback_dib = false;
    // Data replies have no request ID. Drain an old reply before issuing the next request.
    board->discard_response = board->requested_format != 0;
}

void rdp_clipboard_set_active(RDPPasteboard *board, bool active) {
    pthread_mutex_lock(&board->lock);
    board->active = active;
    if (!active) {
        invalidate_receive(board);
        if (board->sync_offer) discard(board);
    }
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
    free(board->data);
    free(board->png);
    board->data = board->png = NULL;
    board->size = board->png_size = 0;
    board->data_sent = false;
    board->sync_offer = false;
    board->result = SHEPRDR_PASTE_FAILED;
}

static RDPPasteboard *lock_channel(CliprdrClientContext *channel) {
    RDPPasteboard *board = channel->custom;
    if (!board) return NULL;
    pthread_mutex_lock(&board->lock);
    if (board->channel == channel && (!board->stopping || !atomic_load(board->stopping))) return board;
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

static bool valid_extent(UINT32 width, UINT32 height) {
    return width && height && width <= 8192 && height <= 8192 && width * height <= 16 * 1024 * 1024;
}

static bool valid_png(const BYTE *data, size_t size) {
    // Bound the raster before copying. ImageIO validates and re-encodes the image on the Mac.
    return data && size >= 45 && size <= 64 * 1024 * 1024 &&
           !memcmp(data, "\x89PNG\r\n\x1a\n\0\0\0\rIHDR", 16) &&
           !memcmp(data + size - 12, "\0\0\0\0IEND", 8) &&
           valid_extent(winpr_Data_Get_UINT32_BE(data + 16), winpr_Data_Get_UINT32_BE(data + 20));
}

static bool valid_dib(const BYTE *data, size_t size) {
    if (!data || size < 40 || size > 64 * 1024 * 1024 + 124) return false;
    const UINT32 header = winpr_Data_Get_UINT32(data);
    const UINT32 width = winpr_Data_Get_UINT32(data + 4);
    const UINT32 raw_height = winpr_Data_Get_UINT32(data + 8);
    const UINT32 height = (raw_height & 0x80000000u) ? 0u - raw_height : raw_height;
    const UINT16 depth = winpr_Data_Get_UINT16(data + 14);
    const UINT32 image_size = winpr_Data_Get_UINT32(data + 20);
    if ((header != 40 && header != 108 && header != 124) || !valid_extent(width, height) ||
        winpr_Data_Get_UINT16(data + 12) != 1 || (depth != 24 && depth != 32) ||
        winpr_Data_Get_UINT32(data + 32)) return false;
    const UINT32 raster = (width * depth + 31) / 32 * 4 * height;
    if (image_size && image_size != raster) return false;
    const UINT32 compression = winpr_Data_Get_UINT32(data + 16);
    if (compression == BI_RGB) return size == header + raster;
#ifdef __linux__
    // The Linux decoder can also read GdkPixbuf's BGRA layout. Accept only
    // that byte order. The 40-byte header stores three masks after it.
    if (compression != BI_BITFIELDS || depth != 32 ||
        size != (header == 40 ? 52 : header) + raster) return false;
    const UINT32 alpha = header == 40 ? 0 : winpr_Data_Get_UINT32(data + 52);
    return winpr_Data_Get_UINT32(data + 40) == 0x00ff0000 &&
           winpr_Data_Get_UINT32(data + 44) == 0x0000ff00 &&
           winpr_Data_Get_UINT32(data + 48) == 0x000000ff &&
           (!alpha || alpha == 0xff000000);
#else
    return false;
#endif
}

static bool valid_payload(UINT32 format, const BYTE *data, size_t size) {
    if (format == CF_UNICODETEXT) return valid_text(data, size);
    if (format == RDP_CLIPBOARD_PNG) return valid_png(data, size);
    return format == CF_DIB && valid_dib(data, size);
}

static UINT request_next(RDPPasteboard *board) {
    if (!board->active || board->requested_format || !board->next_format) return 0;
    const CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = board->next_format};
    const UINT rc = board->channel->ClientFormatDataRequest(board->channel, &request);
    if (!rc) board->requested_format = board->next_format >= 0xc000 ? RDP_CLIPBOARD_PNG : board->next_format;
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
    if (!rc && board->active && board->ready && event && event->formats && channel->ClientFormatDataRequest) {
        bool text = false, dib = false;
        UINT32 png = 0;
        for (UINT32 i = 0; i < event->numFormats; ++i) {
            const CLIPRDR_FORMAT *format = &event->formats[i];
            if (format->formatId == CF_UNICODETEXT) text = true;
            if (format->formatId == CF_DIB) dib = true;
            if (format->formatId >= 0xc000 && format->formatId <= 0xffff && format->formatName &&
                (!strcmp(format->formatName, "PNG") || !strcmp(format->formatName, "image/png"))) {
                png = format->formatId;
            }
        }
        board->next_format = png ? png : dib ? CF_DIB : text ? CF_UNICODETEXT : 0;
        board->fallback_dib = png && dib;
        rc = request_next(board);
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
            valid_payload(board->requested_format, response->requestedFormatData, response->common.dataLen)) {
            BYTE *copy = malloc(response->common.dataLen);
            if (copy) {
                memcpy(copy, response->requestedFormatData, response->common.dataLen);
                board->received = copy;
                board->received_size = response->common.dataLen;
                board->received_format = board->requested_format;
            }
        } else if (!board->discard_response && board->fallback_dib && board->requested_format == RDP_CLIPBOARD_PNG) {
            board->next_format = CF_DIB;
            board->fallback_dib = false;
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
    if (board->awaiting_ack && board->data) {
        if (ack && ack->common.msgFlags == CB_RESPONSE_OK) board->result = SHEPRDR_PASTE_ACCEPTED;
        else discard(board);
    }
    board->awaiting_ack = false;
    pthread_mutex_unlock(&board->lock);
    return 0;
}

static UINT send_data(CliprdrClientContext *channel, const CLIPRDR_FORMAT_DATA_REQUEST *request) {
    RDPPasteboard *board = lock_channel(channel);
    if (!board) return 0;
    CLIPRDR_FORMAT_DATA_RESPONSE response = {.common.msgFlags = CB_RESPONSE_FAIL};
    const UINT32 format = request ? request->requestedFormatId : 0;
    if (board->png && format == RDP_CLIPBOARD_PNG) {
        response.common.msgFlags = CB_RESPONSE_OK;
        response.common.dataLen = board->png_size;
        response.requestedFormatData = board->png;
    } else if (board->data && format == (board->png ? CF_DIB : CF_UNICODETEXT)) {
        response.common.msgFlags = CB_RESPONSE_OK;
        response.common.dataLen = board->size;
        response.requestedFormatData = board->data;
    }
    const UINT rc = channel->ClientFormatDataResponse(channel, &response);
    if (rc == 0 && response.common.msgFlags == CB_RESPONSE_OK) board->data_sent = true;
    pthread_mutex_unlock(&board->lock);
    return rc;
}

static void reset_channel(RDPPasteboard *board) {
    board->channel = NULL;
    board->ready = false;
    board->awaiting_ack = false;
    board->active = false;
    board->requested_format = 0;
    invalidate_receive(board);
    discard(board);
}

void rdp_clipboard_attach(RDPPasteboard *board, CliprdrClientContext *channel) {
    pthread_mutex_lock(&board->lock);
    if (board->channel != channel) reset_channel(board);
    board->channel = channel;
    channel->custom = board;
    channel->MonitorReady = monitor_ready;
    channel->ServerFormatList = server_formats;
    channel->ServerFormatListResponse = format_ack;
    channel->ServerFormatDataResponse = receive_data;
    channel->ServerFormatDataRequest = send_data;
    pthread_mutex_unlock(&board->lock);
}

void rdp_clipboard_detach(RDPPasteboard *board) {
    pthread_mutex_lock(&board->lock);
    reset_channel(board);
    pthread_mutex_unlock(&board->lock);
}

static bool offer(RDPPasteboard *board, const BYTE *data, size_t size, const BYTE *png, size_t png_size, bool paste) {
    pthread_mutex_lock(&board->lock);
    bool offered = false;
    // A guest announcement may race the Mac's final poll. Only an explicit paste
    // or push may supersede unread or in-flight clipboard data under this lock.
    const bool incoming = board->received || board->next_format ||
                          (board->requested_format && !board->discard_response);
    // A paste can reuse a sync already in flight. The guest may even have cached the data.
    if (paste && board->sync_offer && size == board->size && png_size == board->png_size &&
        !memcmp(board->data, data, size) && (!png || !memcmp(board->png, png, png_size))) {
        board->sync_offer = false;
        offered = true;
    } else if ((paste || (board->active && !incoming)) && board->ready && board->channel && !board->awaiting_ack) {
        discard(board);
        board->data = malloc(size);
        if (png) board->png = malloc(png_size);
        if (board->data && (!png || board->png)) {
            memcpy(board->data, data, size);
            board->size = (UINT32)size;
            if (png) memcpy(board->png, png, png_size);
            board->png_size = (UINT32)png_size;
            CLIPRDR_FORMAT formats[] = {
                {.formatId = RDP_CLIPBOARD_PNG, .formatName = "PNG"},
                {.formatId = png ? CF_DIB : CF_UNICODETEXT}
            };
            const CLIPRDR_FORMAT_LIST list = {.numFormats = png ? 2 : 1, .formats = png ? formats : &formats[1]};
            offered = board->channel->ClientFormatList(board->channel, &list) == 0;
        }
        if (offered) {
            invalidate_receive(board);
            board->sync_offer = !paste;
            board->awaiting_ack = true;
            board->result = SHEPRDR_PASTE_WAITING;
        } else discard(board);
    }
    pthread_mutex_unlock(&board->lock);
    return offered;
}

bool rdp_clipboard_offer(RDPPasteboard *board, const BYTE *data, size_t size) {
    return valid_text(data, size) && offer(board, data, size, NULL, 0, true);
}

bool rdp_clipboard_sync_text(RDPPasteboard *board, const BYTE *data, size_t size) {
    return valid_text(data, size) && offer(board, data, size, NULL, 0, false);
}

bool rdp_clipboard_offer_image(RDPPasteboard *board, const BYTE *png, size_t png_size,
                               const BYTE *dib, size_t dib_size, bool paste) {
    return valid_png(png, png_size) && valid_dib(dib, dib_size) && offer(board, dib, dib_size, png, png_size, paste);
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
