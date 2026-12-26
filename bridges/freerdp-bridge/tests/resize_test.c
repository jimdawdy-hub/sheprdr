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

    assert(freerdp_settings_set_uint32(context->settings, FreeRDP_DesktopWidth, 1000));
    assert(freerdp_settings_set_uint32(context->settings, FreeRDP_DesktopHeight, 500));
    assert(desktop_resize(context));
    assert(gdi->width == 1000 && gdi->height == 500 && gdi->stride >= 4000);
    assert(!sheprdr_rdp_snapshot(&session, 0));
    paint_pixel(context, 999, 499, 73);
    SheprdrFrame *updated = sheprdr_rdp_snapshot(&session, revision);
    assert(updated && sheprdr_frame_generation(updated) == 27);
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

int main(void) {
    test_server_resizes_without_changing_generation();
    return 0;
}
