#include "../rdp_clipboard.h"

#undef NDEBUG
#include <assert.h>
#include <freerdp/addin.h>
#include <freerdp/client/channels.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <winpr/user.h>

static unsigned offers, replies, replies_ok;
static unsigned requests;
static UINT32 requested;
static const BYTE expected[] = {'a', 0, 13, 0, 10, 0, 0x3d, 0xd8, 0x03, 0xde, 0, 0};

static UINT capabilities(CliprdrClientContext *channel, const CLIPRDR_CAPABILITIES *caps) {
    assert(caps->cCapabilitiesSets == 1);
    return 0;
}

static UINT formats(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST *list) {
    ++offers;
    assert(list->numFormats == 1 && list->formats[0].formatId == CF_UNICODETEXT);
    return 0;
}

static UINT format_ack(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST_RESPONSE *response) {
    assert(response->common.msgFlags == CB_RESPONSE_OK);
    return 0;
}

static UINT request_remote(CliprdrClientContext *channel, const CLIPRDR_FORMAT_DATA_REQUEST *request) {
    ++requests;
    requested = request->requestedFormatId;
    return 0;
}

static void receive_text(RDPPasteboard *board, CliprdrClientContext *channel) {
    assert(channel->ServerFormatDataResponse != NULL);
    CLIPRDR_FORMAT formats[] = {{.formatId = CF_HDROP}, {.formatId = CF_UNICODETEXT}};
    const CLIPRDR_FORMAT_LIST list = {.formats = formats, .numFormats = 2};
    assert(channel->ServerFormatList(channel, &list) == 0 && requests == 0);
    rdp_clipboard_set_active(board, true);
    assert(channel->ServerFormatList(channel, &list) == 0);
    assert(requests == 1 && requested == CF_UNICODETEXT);
    BYTE transient[sizeof(expected)];
    memcpy(transient, expected, sizeof(expected));
    const CLIPRDR_FORMAT_DATA_RESPONSE response = {
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = sizeof(transient)},
        .requestedFormatData = transient
    };
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    memset(transient, 0, sizeof(transient));
    UINT32 format = 0;
    size_t size = 0;
    BYTE *value = rdp_clipboard_take(board, &format, &size);
    assert(value && format == CF_UNICODETEXT && size == sizeof(expected));
    assert(memcmp(value, expected, size) == 0);
    free(value);
    assert(!rdp_clipboard_take(board, &format, &size));
}

static void stale_responses(RDPPasteboard *board, CliprdrClientContext *channel) {
    CLIPRDR_FORMAT text = {.formatId = CF_UNICODETEXT};
    const CLIPRDR_FORMAT_LIST list = {.formats = &text, .numFormats = 1};
    const CLIPRDR_FORMAT_DATA_RESPONSE response = {
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = sizeof(expected)},
        .requestedFormatData = expected
    };
    UINT32 format;
    size_t size;
    unsigned before = requests;
    assert(channel->ServerFormatList(channel, &list) == 0);
    rdp_clipboard_set_active(board, false);
    rdp_clipboard_set_active(board, true);
    assert(channel->ServerFormatList(channel, &list) == 0);
    assert(requests == before + 1);
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    assert(!rdp_clipboard_take(board, &format, &size));
    assert(requests == before + 2);
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    BYTE *value = rdp_clipboard_take(board, &format, &size);
    assert(value && format == CF_UNICODETEXT && size == sizeof(expected));
    free(value);

    // A newer server clipboard and a local copy both supersede an in-flight read.
    assert(channel->ServerFormatList(channel, &list) == 0);
    assert(channel->ServerFormatList(channel, &list) == 0);
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    assert(!rdp_clipboard_take(board, &format, &size));
    assert(rdp_clipboard_offer(board, expected, sizeof(expected)));
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    assert(!rdp_clipboard_take(board, &format, &size));
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    assert(channel->ServerFormatListResponse(channel, &ack) == 0);
    assert(rdp_clipboard_result(board) == SHEPRDR_PASTE_ACCEPTED);
}

static void malformed_text(RDPPasteboard *board, CliprdrClientContext *channel) {
    const BYTE bad[][8] = {
        {'A', 0, 0, 0, 'B', 0, 0, 0}, // interior null
        {'A', 0, 0, 0xd8, 'B', 0, 0, 0}, // unmatched high surrogate
        {0, 0xdc, 'A', 0, 'B', 0, 0, 0}, // unmatched low surrogate
        {'A', 0, 'B', 0, 'C', 0, 'D', 0} // no terminator
    };
    CLIPRDR_FORMAT text = {.formatId = CF_UNICODETEXT};
    const CLIPRDR_FORMAT_LIST list = {.formats = &text, .numFormats = 1};
    UINT32 format;
    size_t size;
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); ++i) {
        assert(!rdp_clipboard_offer(board, bad[i], sizeof(bad[i])));
        assert(channel->ServerFormatList(channel, &list) == 0);
        const CLIPRDR_FORMAT_DATA_RESPONSE response = {
            .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = sizeof(bad[i])},
            .requestedFormatData = bad[i]
        };
        assert(channel->ServerFormatDataResponse(channel, &response) == 0);
        assert(!rdp_clipboard_take(board, &format, &size));
    }
    assert(channel->ServerFormatList(channel, &list) == 0);
    const CLIPRDR_FORMAT_DATA_RESPONSE oversized = {
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = UINT32_MAX - 1},
        .requestedFormatData = expected
    };
    assert(channel->ServerFormatDataResponse(channel, &oversized) == 0);
    assert(!rdp_clipboard_take(board, &format, &size));
}

static void retired_channel(RDPPasteboard *board, CliprdrClientContext *old) {
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    const CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = CF_UNICODETEXT};
    CliprdrClientContext current = *old;
    rdp_clipboard_detach(board);
    rdp_clipboard_attach(board, &current);
    assert(old->MonitorReady(old, NULL) == 0 && !board->ready);
    assert(current.MonitorReady(&current, NULL) == 0 && board->ready);
    assert(rdp_clipboard_offer(board, expected, sizeof(expected)));
    assert(old->ServerFormatListResponse(old, &ack) == 0);
    assert(old->ServerFormatList(old, NULL) == 0);
    assert(rdp_clipboard_result(board) == SHEPRDR_PASTE_WAITING);
    assert(current.ServerFormatListResponse(&current, &ack) == 0);
    unsigned before = replies_ok;
    assert(old->ServerFormatDataRequest(old, &request) == 0 && replies_ok == before);
    assert(current.ServerFormatDataRequest(&current, &request) == 0 && replies_ok == before + 1);
    rdp_clipboard_detach(board);
}

static UINT data(CliprdrClientContext *channel, const CLIPRDR_FORMAT_DATA_RESPONSE *response) {
    ++replies;
    if (response->common.msgFlags == CB_RESPONSE_OK) {
        ++replies_ok;
        assert(response->common.dataLen == sizeof(expected));
        assert(memcmp(response->requestedFormatData, expected, sizeof(expected)) == 0);
    } else {
        assert(response->common.msgFlags == CB_RESPONSE_FAIL && response->common.dataLen == 0);
    }
    return 0;
}

int main(void) {
    if (!freerdp_channels_load_static_addin_entry(CLIPRDR_SVC_CHANNEL_NAME, NULL, NULL,
                                                  FREERDP_ADDIN_CHANNEL_STATIC | FREERDP_ADDIN_CHANNEL_ENTRYEX)) {
        fputs("FreeRDP was built without the clipboard channel. Run make native-deps.\n", stderr);
        return 1;
    }
    RDPPasteboard board = {0};
    assert(pthread_mutex_init(&board.lock, NULL) == 0);
    CliprdrClientContext channel = {
        .ClientCapabilities = capabilities, .ClientFormatList = formats,
        .ClientFormatDataRequest = request_remote,
        .ClientFormatListResponse = format_ack, .ClientFormatDataResponse = data
    };
    rdp_clipboard_attach(&board, &channel);
    assert(!rdp_clipboard_offer(&board, expected, sizeof(expected)));
    assert(channel.MonitorReady(&channel, NULL) == 0 && offers == 0);
    CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = CF_UNICODETEXT};
    assert(channel.ServerFormatDataRequest(&channel, &request) == 0 && replies_ok == 0);
    assert(rdp_clipboard_offer(&board, expected, sizeof(expected)));
    assert(!rdp_clipboard_offer(&board, expected, sizeof(expected)));
    assert(rdp_clipboard_result(&board) == SHEPRDR_PASTE_WAITING);
    CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    assert(channel.ServerFormatListResponse(&channel, &ack) == 0);
    assert(rdp_clipboard_result(&board) == SHEPRDR_PASTE_ACCEPTED);
    assert(channel.ServerFormatDataRequest(&channel, &request) == 0 && replies_ok == 1);
    assert(board.data_sent);
    request.requestedFormatId = CF_HDROP;
    assert(channel.ServerFormatDataRequest(&channel, &request) == 0 && replies_ok == 1);
    assert(rdp_clipboard_offer(&board, expected, sizeof(expected)));
    rdp_clipboard_cancel(&board);
    assert(!board.data_sent);
    assert(!rdp_clipboard_offer(&board, expected, sizeof(expected)));
    assert(channel.ServerFormatListResponse(&channel, &ack) == 0);
    assert(rdp_clipboard_result(&board) == SHEPRDR_PASTE_FAILED);
    request.requestedFormatId = CF_UNICODETEXT;
    assert(channel.ServerFormatDataRequest(&channel, &request) == 0 && replies_ok == 1);
    assert(rdp_clipboard_offer(&board, expected, sizeof(expected)));
    assert(channel.ServerFormatList(&channel, NULL) == 0);
    assert(channel.ServerFormatListResponse(&channel, &ack) == 0);
    assert(rdp_clipboard_result(&board) == SHEPRDR_PASTE_FAILED && offers == 3 && replies == 4);
    receive_text(&board, &channel);
    stale_responses(&board, &channel);
    malformed_text(&board, &channel);
    retired_channel(&board, &channel);
    rdp_clipboard_detach(&board);
    assert(!rdp_clipboard_offer(&board, expected, sizeof(expected)));
    pthread_mutex_destroy(&board.lock);
}
