// Exercise the transport's private channel and GDI callbacks without a network peer.
#include "../rdp_session.c"

#undef NDEBUG
#include <assert.h>
#include <freerdp/gdi/bitmap.h>
#include <freerdp/gdi/dc.h>

static void paint_pixel(rdpContext *context, int x, int y, uint8_t value) {
    rdpGdi *gdi = context->gdi;
    assert(begin_paint(context));
    gdi->primary_buffer[(size_t)y * gdi->stride + (size_t)x * 4] = value;
    *gdi->primary->hdc->hwnd->invalid = (GDI_RGN){.x = x, .y = y, .w = 1, .h = 1, .null = FALSE};
    assert(end_paint(context));
}

static void test_server_resizes_without_changing_generation(void) {
    SheprdrRDPSession session = {.instance = freerdp_new(), .generation = 27};
    assert(session.instance);
    session.instance->ContextSize = sizeof(SessionContext);
    assert(freerdp_context_new(session.instance));
    rdpContext *context = session.instance->context;
    ((SessionContext *)context)->owner = &session;
    atomic_init(&session.phase, SHEPRDR_RDP_READY);
    session.frames = sheprdr_frame_store_create();
    assert(session.frames && sheprdr_frame_store_begin(session.frames, session.generation, 800, 600));

    // Bootstrap a primary surface without the server's negotiated bitmap cache.
    rdpGdi *gdi = context->gdi = calloc(1, sizeof(*gdi));
    assert(gdi);
    gdi->context = context;
    gdi->hdc = gdi_GetDC();
    assert(gdi->hdc);
    gdi->hdc->format = gdi->dstFormat = PIXEL_FORMAT_BGRX32;
    gdi->primary = calloc(1, sizeof(*gdi->primary));
    assert(gdi->primary);
    gdi->primary->hdc = gdi_CreateCompatibleDC(gdi->hdc);
    gdi->primary->bitmap = gdi_CreateCompatibleBitmap(gdi->hdc, 1, 1);
    assert(gdi->primary->hdc && gdi->primary->bitmap && gdi_resize(gdi, 800, 600));
    paint_pixel(context, 799, 599, 31);
    SheprdrFrame *original = sheprdr_rdp_snapshot(&session, 0);
    assert(original && sheprdr_frame_width(original) == 800);
    const uint64_t revision = sheprdr_frame_revision(original);
    const SheprdrFrameActivity activity = sheprdr_rdp_frame_activity(&session);
    assert(activity.revision == revision && activity.damage_time_ns > 0);

    assert(freerdp_settings_set_uint32(context->settings, FreeRDP_DesktopWidth, 1000));
    assert(freerdp_settings_set_uint32(context->settings, FreeRDP_DesktopHeight, 500));
    assert(desktop_resize(context));
    assert(gdi->width == 1000 && gdi->height == 500 && gdi->stride >= 4000);
    assert(!sheprdr_rdp_snapshot(&session, 0));
    assert(sheprdr_rdp_frame_activity(&session).revision == revision);
    paint_pixel(context, 999, 499, 73);
    SheprdrFrame *updated = sheprdr_rdp_snapshot(&session, revision);
    assert(updated && sheprdr_frame_generation(updated) == 27);
    assert(sheprdr_rdp_frame_activity(&session).revision == sheprdr_frame_revision(updated));
    atomic_store(&session.phase, SHEPRDR_RDP_STOPPED);
    assert(sheprdr_rdp_frame_activity(&session).revision == 0);
    atomic_store(&session.phase, SHEPRDR_RDP_READY);
    assert(sheprdr_frame_width(updated) == 1000 && sheprdr_frame_height(updated) == 500);
    assert(sheprdr_frame_pixels(updated)[499 * sheprdr_frame_stride(updated) + 999 * 4] == 73);
    assert(desktop_resize(context));
    assert(!sheprdr_rdp_snapshot(&session, sheprdr_frame_revision(updated)));
    assert(freerdp_settings_set_uint32(context->settings, FreeRDP_DesktopWidth, 8193));
    assert(!desktop_resize(context) && gdi->width == 1000);
    assert(sheprdr_frame_pixels(original)[599 * sheprdr_frame_stride(original) + 799 * 4] == 31);
    sheprdr_frame_release(updated);
    sheprdr_frame_release(original);
    sheprdr_frame_store_destroy(session.frames);
    gdi_free(session.instance);
    freerdp_context_free(session.instance);
    freerdp_free(session.instance);
}

static unsigned layouts;
static UINT layout_result;
static UINT32 last_width, last_height;

static UINT receive_layout(DispClientContext *channel, UINT32 count, DISPLAY_CONTROL_MONITOR_LAYOUT *layout) {
    assert(channel && count == 1 && layout);
    assert(layout->Flags == DISPLAY_CONTROL_MONITOR_PRIMARY && layout->Left == 0 && layout->Top == 0);
    last_width = layout->Width;
    last_height = layout->Height;
    assert(layout->PhysicalWidth >= 10 && layout->PhysicalHeight >= 10);
    assert(layout->DesktopScaleFactor == 100 && layout->DeviceScaleFactor == 100);
    ++layouts;
    return layout_result;
}

static void test_resize_waits_for_caps_and_uses_the_latest_valid_request(void) {
    layouts = 0;
    layout_result = CHANNEL_RC_NOT_OPEN;
    SheprdrRDPSession session = {.instance = freerdp_new(), .generation = 33};
    assert(session.instance);
    session.instance->ContextSize = sizeof(SessionContext);
    assert(freerdp_context_new(session.instance));
    SessionContext *context = (SessionContext *)session.instance->context;
    context->owner = &session;
    SheprdrRDPOptions options = {.host = "127.0.0.1", .port = 3389, .width = 800, .height = 600};
    assert(configure(session.instance, &options));
    assert(freerdp_settings_get_bool(context->base.settings, FreeRDP_RedirectClipboard));
    assert(freerdp_settings_get_uint32(context->base.settings, FreeRDP_ClipboardFeatureMask) ==
           (CLIPRDR_FLAG_LOCAL_TO_REMOTE | CLIPRDR_FLAG_REMOTE_TO_LOCAL));
    assert(!freerdp_settings_get_bool(context->base.settings, FreeRDP_SupportDisplayControl));
    assert(!freerdp_settings_get_bool(context->base.settings, FreeRDP_DynamicResolutionUpdate));
    atomic_init(&session.phase, SHEPRDR_RDP_READY);
    atomic_init(&session.stopping, false);
    assert(pthread_mutex_init(&session.input_lock, NULL) == 0);
    session.wake = CreateEvent(NULL, TRUE, FALSE, NULL);
    assert(session.wake);
    assert(!sheprdr_rdp_request_resize(&session, 33, 1280, 720));
    session.dynamic_resolution = options.dynamic_resolution = true;
    assert(configure(session.instance, &options));
    assert(freerdp_settings_get_bool(context->base.settings, FreeRDP_SupportDisplayControl));
    assert(freerdp_settings_get_bool(context->base.settings, FreeRDP_DynamicResolutionUpdate));
    assert(sheprdr_rdp_request_resize(&session, 33, 900, 640));
    assert(WaitForSingleObject(session.wake, 0) == WAIT_OBJECT_0);
    assert(service_resize(&session, GetTickCount64()) == INFINITE && layouts == 0);

    DispClientContext channel = {.SendMonitorLayout = receive_layout};
    const ChannelConnectedEventArgs opened = {.name = DISP_DVC_CHANNEL_NAME, .pInterface = &channel};
    const ChannelDisconnectedEventArgs closed = {.name = DISP_DVC_CHANNEL_NAME, .pInterface = &channel};
    channel_connected(context, &opened);
    assert(channel.DisplayControlCaps);
    assert(sheprdr_rdp_request_resize(&session, 33, 1281, 720));
    assert(!sheprdr_rdp_request_resize(&session, 32, 1024, 768));
    assert(!sheprdr_rdp_request_resize(&session, 33, 199, 720));
    assert(!sheprdr_rdp_request_resize(&session, 33, 1920, 8193));
    assert(service_resize(&session, GetTickCount64()) == INFINITE && layouts == 0);
    const UINT64 now = GetTickCount64();
    assert(channel.DisplayControlCaps(&channel, 1, 1920, 1080) == CHANNEL_RC_OK);
    const DWORD delay = service_resize(&session, now);
    assert(delay > 0 && delay != INFINITE && layouts == 0);
    assert(service_resize(&session, now + delay) == INFINITE && layouts == 1);
    assert(last_width == 1280 && last_height == 720);
    assert(service_resize(&session, now + delay + 1000) == INFINITE && layouts == 1);
    assert(atomic_load(&session.phase) == SHEPRDR_RDP_READY);
    // The previous send raced channel closure. Swift does not resend a settled size.
    channel_disconnected(context, &closed);
    assert(service_resize(&session, now + delay + 1500) == INFINITE && layouts == 1);
    channel_connected(context, &opened);
    assert(service_resize(&session, now + delay + 2000) == INFINITE && layouts == 1);
    layout_result = CHANNEL_RC_OK;
    assert(channel.DisplayControlCaps(&channel, 1, 1920, 1080) == CHANNEL_RC_OK);
    const UINT64 resumed = now + delay + 2500;
    assert(service_resize(&session, resumed) == INFINITE && layouts == 2);
    assert(last_width == 1280 && last_height == 720);
    assert(service_resize(&session, resumed + 1000) == INFINITE && layouts == 2);

    assert(sheprdr_rdp_request_resize(&session, 33, 3840, 2160));
    assert(service_resize(&session, resumed + 2000) == INFINITE && layouts == 2);
    assert(sheprdr_rdp_request_resize(&session, 33, 1280, 720));
    channel_disconnected(context, &closed);
    assert(service_resize(&session, resumed + 3000) == INFINITE && layouts == 2);
    atomic_store(&session.stopping, true);
    assert(!sheprdr_rdp_request_resize(&session, 33, 1280, 720));
    CloseHandle(session.wake);
    pthread_mutex_destroy(&session.input_lock);
    freerdp_context_free(session.instance);
    freerdp_free(session.instance);
}

static UINT request_during_send(DispClientContext *channel, UINT32 count, DISPLAY_CONTROL_MONITOR_LAYOUT *layout) {
    SheprdrRDPSession *session = channel->custom;
    assert(sheprdr_rdp_request_resize(session, session->generation, 1440, 900));
    return receive_layout(channel, count, layout);
}

static UINT handoff_during_send(DispClientContext *channel, UINT32 count, DISPLAY_CONTROL_MONITOR_LAYOUT *layout) {
    const UINT result = receive_layout(channel, count, layout);
    // FreeRDP reuses the plugin's context across channel openings.
    SessionContext context = {.owner = channel->custom};
    const ChannelDisconnectedEventArgs closed = {.name = DISP_DVC_CHANNEL_NAME, .pInterface = channel};
    const ChannelConnectedEventArgs opened = {.name = DISP_DVC_CHANNEL_NAME, .pInterface = channel};
    channel_disconnected(&context, &closed);
    channel_connected(&context, &opened);
    assert(channel->DisplayControlCaps(channel, 1, 1920, 1080) == CHANNEL_RC_OK);
    return result;
}

static void test_resize_coalesces_updates_and_replays_after_a_successful_handoff(void) {
    SheprdrRDPSession session = {.generation = 42, .dynamic_resolution = true};
    SessionContext context = {.owner = &session};
    atomic_init(&session.phase, SHEPRDR_RDP_READY);
    atomic_init(&session.stopping, false);
    assert(pthread_mutex_init(&session.input_lock, NULL) == 0);
    session.wake = CreateEvent(NULL, TRUE, FALSE, NULL);
    assert(session.wake);
    layouts = 0;
    layout_result = CHANNEL_RC_OK;
    DispClientContext channel = {.SendMonitorLayout = receive_layout};
    const ChannelConnectedEventArgs opened = {.name = DISP_DVC_CHANNEL_NAME, .pInterface = &channel};
    const ChannelDisconnectedEventArgs closed = {.name = DISP_DVC_CHANNEL_NAME, .pInterface = &channel};
    channel_connected(&context, &opened);
    assert(channel.DisplayControlCaps(&channel, 1, 1920, 1080) == CHANNEL_RC_OK);
    // Advance the worker clock past any real-time caps callback during this test.
    const UINT64 now = GetTickCount64() + 60000;
    assert(service_resize(&session, now) == INFINITE && layouts == 0);
    assert(sheprdr_rdp_request_resize(&session, 42, 1280, 720));
    assert(service_resize(&session, now) == INFINITE && layouts == 1);
    assert(sheprdr_rdp_request_resize(&session, 42, 1440, 900));
    assert(service_resize(&session, now + 100) == 400 && layouts == 1);
    assert(sheprdr_rdp_request_resize(&session, 42, 1601, 900));
    assert(service_resize(&session, now + 499) == 1 && layouts == 1);
    assert(service_resize(&session, now + 500) == INFINITE && layouts == 2);
    assert(last_width == 1600 && last_height == 900);

    channel_disconnected(&context, &closed);
    channel_connected(&context, &opened);
    assert(channel.DisplayControlCaps(&channel, 1, 1920, 1080) == CHANNEL_RC_OK);
    assert(service_resize(&session, now + 999) == 1 && layouts == 2);
    assert(service_resize(&session, now + 1000) == INFINITE && layouts == 3);
    assert(last_width == 1600 && last_height == 900);
    assert(service_resize(&session, now + 1500) == INFINITE && layouts == 3);

    // While waiting for the disconnect callback, a new window size must stay queued.
    layout_result = CHANNEL_RC_NOT_OPEN;
    assert(sheprdr_rdp_request_resize(&session, 42, 1440, 900));
    assert(service_resize(&session, now + 1500) == INFINITE && layouts == 4);
    assert(sheprdr_rdp_request_resize(&session, 42, 1536, 864));
    assert(service_resize(&session, now + 2000) == INFINITE && layouts == 4);
    channel_disconnected(&context, &closed);
    channel_connected(&context, &opened);
    layout_result = CHANNEL_RC_OK;
    assert(channel.DisplayControlCaps(&channel, 1, 1920, 1080) == CHANNEL_RC_OK);
    assert(service_resize(&session, now + 2500) == INFINITE && layouts == 5);
    assert(last_width == 1536 && last_height == 864);

    // A stale send result must not disable a channel that already renegotiated.
    channel.SendMonitorLayout = handoff_during_send;
    layout_result = CHANNEL_RC_NOT_OPEN;
    assert(sheprdr_rdp_request_resize(&session, 42, 1728, 972));
    assert(service_resize(&session, now + 3000) == INFINITE && layouts == 6);
    channel.SendMonitorLayout = receive_layout;
    layout_result = CHANNEL_RC_OK;
    assert(service_resize(&session, now + 3500) == INFINITE && layouts == 7);
    assert(last_width == 1728 && last_height == 972);
    assert(service_resize(&session, now + 4000) == INFINITE && layouts == 7);

    // A send completing late must consume only its own size, never a newer request.
    channel.SendMonitorLayout = request_during_send;
    assert(sheprdr_rdp_request_resize(&session, 42, 1280, 720));
    assert(service_resize(&session, now + 4000) == INFINITE && layouts == 8);
    assert(service_resize(&session, now + 4500) == INFINITE && layouts == 9);
    assert(last_width == 1440 && last_height == 900);
    channel.SendMonitorLayout = receive_layout;
    assert(service_resize(&session, now + 5000) == INFINITE && layouts == 9);
    channel_disconnected(&context, &closed);
    CloseHandle(session.wake);
    pthread_mutex_destroy(&session.input_lock);
}

static UINT offer_clipboard(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST *list) {
    assert(list->numFormats == 1 && list->formats[0].formatId == SHEPRDR_RDP_CLIPBOARD_TEXT);
    return CHANNEL_RC_OK;
}

static void test_clipboard_session_scope(void) {
    SheprdrRDPSession session = {.generation = 14};
    atomic_init(&session.phase, SHEPRDR_RDP_READY);
    atomic_init(&session.stopping, false);
    assert(pthread_mutex_init(&session.clipboard.lock, NULL) == 0);
    CliprdrClientContext channel = {.ClientFormatList = offer_clipboard};
    rdp_clipboard_attach(&session.clipboard, &channel);
    assert(!sheprdr_rdp_clipboard_connected(&session));
    session.clipboard.ready = true;
    assert(sheprdr_rdp_clipboard_connected(&session));
    sheprdr_rdp_set_clipboard_active(&session, true);
    assert(session.clipboard.active);
    session.clipboard.received = calloc(4, 1);
    session.clipboard.received_format = SHEPRDR_RDP_CLIPBOARD_TEXT;
    session.clipboard.received_size = 4;
    const SheprdrRDPClipboardData value = sheprdr_rdp_take_clipboard(&session);
    assert(value.data && value.size == 4 && value.format == SHEPRDR_RDP_CLIPBOARD_TEXT);
    free(value.data);
    assert(!sheprdr_rdp_take_clipboard(&session).data);
    const BYTE text[] = {'a', 0, 0, 0};
    assert(sheprdr_rdp_sync_text(&session, text, sizeof(text)));
    assert(sheprdr_rdp_clipboard_connected(&session) && !sheprdr_rdp_clipboard_ready(&session));
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    sheprdr_rdp_set_clipboard_active(&session, false);
    assert(channel.ServerFormatListResponse(&channel, &ack) == 0);
    assert(sheprdr_rdp_paste_result(&session) == SHEPRDR_PASTE_FAILED);
    // An explicit push may be in flight while another desktop has focus.
    assert(sheprdr_rdp_offer_text(&session, text, sizeof(text)));
    sheprdr_rdp_set_clipboard_active(&session, false);
    assert(channel.ServerFormatListResponse(&channel, &ack) == 0);
    assert(sheprdr_rdp_paste_result(&session) == SHEPRDR_PASTE_ACCEPTED);
    atomic_store(&session.stopping, true);
    sheprdr_rdp_set_clipboard_active(&session, true);
    assert(!session.clipboard.active && !sheprdr_rdp_clipboard_connected(&session));
    assert(!sheprdr_rdp_clipboard_ready(&session) && !sheprdr_rdp_take_clipboard(&session).data);
    assert(!sheprdr_rdp_offer_text(&session, text, sizeof(text)));
    assert(!sheprdr_rdp_sync_text(&session, text, sizeof(text)));
    assert(!sheprdr_rdp_offer_image(&session, NULL, 0, NULL, 0, true));
    rdp_clipboard_detach(&session.clipboard);
    pthread_mutex_destroy(&session.clipboard.lock);
}

static void test_certificate_rejection_dominates_a_later_transport_error(void) {
    SheprdrRDPSession session = {.instance = freerdp_new(), .generation = 15};
    assert(session.instance);
    session.instance->ContextSize = sizeof(SessionContext);
    assert(freerdp_context_new(session.instance));
    ((SessionContext *)session.instance->context)->owner = &session;
    atomic_init(&session.phase, SHEPRDR_RDP_CONNECTING);
    atomic_init(&session.protocol_error, FREERDP_ERROR_CONNECT_TRANSPORT_FAILED);
    assert(!verify_certificate(session.instance, NULL, 0, "localhost", 3389, 0));
    atomic_store(&session.phase, SHEPRDR_RDP_FAILED);
    assert(sheprdr_rdp_status(&session).protocol_error == FREERDP_ERROR_TLS_CONNECT_FAILED);
    session.certificate_changed = true;
    assert(sheprdr_rdp_certificate_failure(&session).certificate_changed);
    freerdp_context_free(session.instance);
    freerdp_free(session.instance);
}

int main(void) {
    test_certificate_rejection_dominates_a_later_transport_error();
    test_clipboard_session_scope();
    test_server_resizes_without_changing_generation();
    test_resize_waits_for_caps_and_uses_the_latest_valid_request();
    test_resize_coalesces_updates_and_replays_after_a_successful_handoff();
    return 0;
}
