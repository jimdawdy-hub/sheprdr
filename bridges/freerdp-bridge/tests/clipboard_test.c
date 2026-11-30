#include "../rdp_clipboard.h"

#undef NDEBUG
#include <assert.h>
#include <freerdp/addin.h>
#include <freerdp/client/channels.h>
#include <stdio.h>
#include <string.h>
#include <winpr/user.h>

static unsigned offers, replies, replies_ok;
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
    rdp_clipboard_detach(&board);
    assert(!rdp_clipboard_offer(&board, expected, sizeof(expected)));
    pthread_mutex_destroy(&board.lock);
}
