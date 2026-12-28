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
static bool offers_image;
static UINT32 expected_format;
static const BYTE expected[] = {'a', 0, 13, 0, 10, 0, 0x3d, 0xd8, 0x03, 0xde, 0, 0};
// A single red pixel in each clipboard representation.
static const BYTE png[] = {
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68,
    82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0, 144,
    119, 83, 222, 0, 0, 0, 12, 73, 68, 65, 84, 120, 156, 99, 248,
    207, 192, 0, 0, 3, 1, 1, 0, 201, 254, 146, 239, 0, 0, 0,
    0, 73, 69, 78, 68, 174, 66, 96, 130
};
static const BYTE dib[44] = {[0] = 40, [4] = 1, [8] = 1, [12] = 1, [14] = 24, [20] = 4, [42] = 255};

static UINT capabilities(CliprdrClientContext *channel, const CLIPRDR_CAPABILITIES *caps) {
    assert(caps->cCapabilitiesSets == 1);
    return 0;
}

static UINT formats(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST *list) {
    ++offers;
    if (offers_image) {
        assert(list->numFormats == 2 && list->formats[0].formatId == RDP_CLIPBOARD_PNG);
        assert(strcmp(list->formats[0].formatName, "PNG") == 0 && list->formats[1].formatId == CF_DIB);
    } else assert(list->numFormats == 1 && list->formats[0].formatId == CF_UNICODETEXT);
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

static void guest_copy_beats_background_sync(RDPPasteboard *board, CliprdrClientContext *channel) {
    CLIPRDR_FORMAT text = {.formatId = CF_UNICODETEXT};
    const CLIPRDR_FORMAT_LIST list = {.formats = &text, .numFormats = 1};
    const CLIPRDR_FORMAT_DATA_RESPONSE response = {
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = sizeof(expected)},
        .requestedFormatData = expected
    };
    const unsigned before = offers;
    assert(channel->ServerFormatList(channel, &list) == 0);
    assert(!rdp_clipboard_sync_text(board, expected, sizeof(expected)));
    // A newer copy queues behind the first untagged reply.
    assert(channel->ServerFormatList(channel, &list) == 0);
    assert(!rdp_clipboard_sync_text(board, expected, sizeof(expected)));
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    offers_image = true;
    assert(!rdp_clipboard_offer_image(board, png, sizeof(png), dib, sizeof(dib), false));
    offers_image = false;
    assert(offers == before);
    UINT32 format;
    size_t size;
    BYTE *value = rdp_clipboard_take(board, &format, &size);
    assert(value && format == CF_UNICODETEXT && size == sizeof(expected));
    assert(memcmp(value, expected, size) == 0);
    free(value);
    assert(rdp_clipboard_sync_text(board, expected, sizeof(expected)));
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    assert(channel->ServerFormatListResponse(channel, &ack) == 0);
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

static void remote_images(RDPPasteboard *board, CliprdrClientContext *channel) {
    CLIPRDR_FORMAT formats[] = {{.formatId = CF_UNICODETEXT}, {.formatId = CF_DIB},
                                 {.formatId = 0xd123, .formatName = "PNG"}};
    CLIPRDR_FORMAT_LIST list = {.formats = formats, .numFormats = 3};
    CLIPRDR_FORMAT_DATA_RESPONSE response = {
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = sizeof(png)}, .requestedFormatData = png
    };
    assert(channel->ServerFormatList(channel, &list) == 0 && requested == 0xd123);
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    UINT32 format;
    size_t size;
    BYTE *value = rdp_clipboard_take(board, &format, &size);
    assert(value && format == 0xc001 && size == sizeof(png) && memcmp(value, png, size) == 0);
    free(value);

    formats[2].formatName = "image/png";
    assert(channel->ServerFormatList(channel, &list) == 0 && requested == 0xd123);
    response.common.msgFlags = CB_RESPONSE_FAIL;
    assert(channel->ServerFormatDataResponse(channel, &response) == 0 && requested == CF_DIB);
    response = (CLIPRDR_FORMAT_DATA_RESPONSE){
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = sizeof(dib)}, .requestedFormatData = dib
    };
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    value = rdp_clipboard_take(board, &format, &size);
    assert(value && format == CF_DIB && size == sizeof(dib) && memcmp(value, dib, size) == 0);
    free(value);
    const unsigned before = requests;
    formats[0] = (CLIPRDR_FORMAT){.formatId = CF_HDROP, .formatName = "PNG"};
    formats[1] = (CLIPRDR_FORMAT){.formatId = 0xc001, .formatName = "FileContents"};
    list.numFormats = 2;
    assert(channel->ServerFormatList(channel, &list) == 0 && requests == before);
}

static void reject_image(RDPPasteboard *board, CliprdrClientContext *channel, UINT32 id,
                         const BYTE *data, UINT32 length) {
    CLIPRDR_FORMAT format = {.formatId = id, .formatName = id == CF_DIB ? NULL : "PNG"};
    const CLIPRDR_FORMAT_LIST list = {.formats = &format, .numFormats = 1};
    const CLIPRDR_FORMAT_DATA_RESPONSE response = {
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = length}, .requestedFormatData = data
    };
    assert(channel->ServerFormatList(channel, &list) == 0 && requested == id);
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    size_t size;
    UINT32 received;
    assert(!rdp_clipboard_take(board, &received, &size));
}

static void bitfield_images(RDPPasteboard *board, CliprdrClientContext *channel) {
    // A 1x1 BITMAPV4HEADER with BGRA masks, as emitted by GdkPixbuf.
    BYTE image[112] = {
        [0] = 108, [4] = 1, [8] = 1, [12] = 1, [14] = 32, [16] = 3, [20] = 4,
        [42] = 255, [45] = 255, [48] = 255, [55] = 255, [110] = 255, [111] = 255
    };
#ifdef __linux__
    CLIPRDR_FORMAT format = {.formatId = CF_DIB};
    const CLIPRDR_FORMAT_LIST list = {.formats = &format, .numFormats = 1};
    const CLIPRDR_FORMAT_DATA_RESPONSE response = {
        .common = {.msgFlags = CB_RESPONSE_OK, .dataLen = sizeof(image)}, .requestedFormatData = image
    };
    assert(channel->ServerFormatList(channel, &list) == 0 && requested == CF_DIB);
    assert(channel->ServerFormatDataResponse(channel, &response) == 0);
    UINT32 received;
    size_t size;
    BYTE *value = rdp_clipboard_take(board, &received, &size);
    assert(value && received == CF_DIB && size == sizeof(image) && !memcmp(value, image, size));
    free(value);
#else
    reject_image(board, channel, CF_DIB, image, sizeof(image));
#endif
    const unsigned fields[] = {14, 16, 42, 45, 48, 55};
    for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); ++i) {
        image[fields[i]] ^= 8;
        reject_image(board, channel, CF_DIB, image, sizeof(image));
        image[fields[i]] ^= 8;
    }
    reject_image(board, channel, CF_DIB, image, sizeof(image) - 1);
    image[0] = 40;
    reject_image(board, channel, CF_DIB, image, 44);
    reject_image(board, channel, CF_DIB, image, 55);
    reject_image(board, channel, CF_DIB, image, 57);
}

static void malformed_images(RDPPasteboard *board, CliprdrClientContext *channel) {
    reject_image(board, channel, CF_DIB, dib, sizeof(dib) - 1);
    reject_image(board, channel, CF_DIB, dib, UINT32_MAX);
    BYTE malformed[sizeof(dib)];
    const unsigned invalid[] = {0, 4, 8, 12, 14, 16, 32};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i) {
        memcpy(malformed, dib, sizeof(malformed));
        memset(malformed + invalid[i], 0xff, 2);
        reject_image(board, channel, CF_DIB, malformed, sizeof(malformed));
    }
    reject_image(board, channel, 0xd123, png, sizeof(png) - 1);
    reject_image(board, channel, 0xd123, png, UINT32_MAX);
    BYTE huge[sizeof(png)];
    memcpy(huge, png, sizeof(huge));
    memset(huge + 16, 0xff, 8);
    reject_image(board, channel, 0xd123, huge, sizeof(huge));
    reject_image(board, channel, 0xd123, dib, sizeof(dib));
}

static void offer_images(RDPPasteboard *board, CliprdrClientContext *channel) {
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = CF_UNICODETEXT};
    BYTE transient[sizeof(png)];
    memcpy(transient, png, sizeof(png));
    offers_image = true;
    assert(!rdp_clipboard_offer_image(board, transient, sizeof(png) - 1, dib, sizeof(dib), true));
    assert(!rdp_clipboard_offer_image(board, transient, sizeof(png), dib, sizeof(dib) - 1, true));
    assert(rdp_clipboard_offer_image(board, transient, sizeof(png), dib, sizeof(dib), true));
    memset(transient, 0, sizeof(png));
    assert(channel->ServerFormatListResponse(channel, &ack) == 0);
    assert(rdp_clipboard_result(board) == SHEPRDR_PASTE_ACCEPTED);
    const unsigned before = replies_ok;
    assert(channel->ServerFormatDataRequest(channel, &request) == 0 && replies_ok == before);
    assert(!board->data_sent);
    expected_format = request.requestedFormatId = CF_DIB;
    assert(channel->ServerFormatDataRequest(channel, &request) == 0 && replies_ok == before + 1);
    assert(board->data_sent);
    expected_format = request.requestedFormatId = RDP_CLIPBOARD_PNG;
    assert(channel->ServerFormatDataRequest(channel, &request) == 0 && replies_ok == before + 2);
    rdp_clipboard_cancel(board);
    assert(channel->ServerFormatDataRequest(channel, &request) == 0 && replies_ok == before + 2);
    expected_format = 0;
    offers_image = false;
}

static void promote_sync(RDPPasteboard *board, CliprdrClientContext *channel) {
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    const CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = CF_UNICODETEXT};
    const unsigned before = offers;
    const BYTE other[] = {'b', 0, 0, 0};
    rdp_clipboard_set_active(board, true);
    assert(rdp_clipboard_sync_text(board, expected, sizeof(expected)));
    assert(!rdp_clipboard_offer(board, other, sizeof(other)));
    assert(rdp_clipboard_offer(board, expected, sizeof(expected)));
    assert(offers == before + 1 && rdp_clipboard_result(board) == SHEPRDR_PASTE_WAITING);
    assert(channel->ServerFormatListResponse(channel, &ack) == 0);
    assert(rdp_clipboard_result(board) == SHEPRDR_PASTE_ACCEPTED);
    rdp_clipboard_set_active(board, false);
    assert(channel->ServerFormatDataRequest(channel, &request) == 0 && board->data_sent);
    rdp_clipboard_set_active(board, true);
    assert(rdp_clipboard_sync_text(board, expected, sizeof(expected)));
    rdp_clipboard_set_active(board, false);
    assert(channel->ServerFormatListResponse(channel, &ack) == 0);
    assert(channel->ServerFormatDataRequest(channel, &request) == 0 && !board->data_sent);
    assert(!rdp_clipboard_sync_text(board, expected, sizeof(expected)));
    assert(!rdp_clipboard_offer_image(board, png, sizeof(png), dib, sizeof(dib), false));
    rdp_clipboard_set_active(board, true);
    offers_image = true;
    assert(rdp_clipboard_offer_image(board, png, sizeof(png), dib, sizeof(dib), false));
    assert(channel->ServerFormatListResponse(channel, &ack) == 0);
    assert(rdp_clipboard_offer_image(board, png, sizeof(png), dib, sizeof(dib), true));
    assert(offers == before + 3 && rdp_clipboard_result(board) == SHEPRDR_PASTE_ACCEPTED);
    offers_image = false;
}

static void retired_channel(RDPPasteboard *board, CliprdrClientContext *old) {
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    const CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = CF_UNICODETEXT};
    CliprdrClientContext current = *old;
    // Replacement must not inherit a previous channel's clipboard, even without a detach.
    assert(board->ready);
    rdp_clipboard_attach(board, &current);
    assert(!board->ready && !board->data && !board->active);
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
        const BYTE *bytes = expected_format == CF_DIB ? dib : expected_format == RDP_CLIPBOARD_PNG ? png : expected;
        const size_t size = expected_format == CF_DIB ? sizeof(dib) : expected_format == RDP_CLIPBOARD_PNG ? sizeof(png) : sizeof(expected);
        assert(response->common.dataLen == size);
        assert(memcmp(response->requestedFormatData, bytes, size) == 0);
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
    guest_copy_beats_background_sync(&board, &channel);
    malformed_text(&board, &channel);
    remote_images(&board, &channel);
    bitfield_images(&board, &channel);
    malformed_images(&board, &channel);
    offer_images(&board, &channel);
    promote_sync(&board, &channel);
    retired_channel(&board, &channel);
    rdp_clipboard_detach(&board);
    assert(!rdp_clipboard_offer(&board, expected, sizeof(expected)));
    pthread_mutex_destroy(&board.lock);
}
