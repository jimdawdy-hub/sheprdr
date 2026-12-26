// Exercise our private session configuration against the packaged FreeRDP plugins.
#include "../rdp_session.c"

#undef NDEBUG
#include <assert.h>
#include <freerdp/client/rdpgfx.h>
#include <freerdp/dvc.h>
#include <winpr/cast.h>

static rdpContext *context;
static IWTSPlugin *plugin;
static IWTSListener listener;
static IWTSListenerCallback *incoming;
static bool avc420, avc444;

static UINT register_plugin(IDRDYNVC_ENTRY_POINTS *entries, const char *name, IWTSPlugin *value) {
    (void)entries;
    assert(strcmp(name, RDPGFX_DVC_CHANNEL_NAME) == 0);
    plugin = value;
    return CHANNEL_RC_OK;
}

static IWTSPlugin *get_plugin(IDRDYNVC_ENTRY_POINTS *entries, const char *name) {
    (void)entries;
    (void)name;
    return plugin;
}

static rdpContext *get_context(IDRDYNVC_ENTRY_POINTS *entries) {
    (void)entries;
    return context;
}

static rdpSettings *get_settings(IDRDYNVC_ENTRY_POINTS *entries) {
    return get_context(entries)->settings;
}

static UINT create_listener(IWTSVirtualChannelManager *manager, const char *name, ULONG flags,
                            IWTSListenerCallback *callback, IWTSListener **result) {
    (void)manager;
    (void)flags;
    assert(strcmp(name, RDPGFX_DVC_CHANNEL_NAME) == 0);
    incoming = callback;
    *result = &listener;
    return CHANNEL_RC_OK;
}

static UINT capture_caps(RdpgfxClientContext *gfx, const RDPGFX_CAPS_ADVERTISE_PDU *caps) {
    (void)gfx;
    for (size_t i = 0; i < caps->capsSetCount; ++i) {
        const RDPGFX_CAPSET *set = &caps->capsSets[i];
        if (set->version == RDPGFX_CAPVERSION_81)
            avc420 = (set->flags & RDPGFX_CAPS_FLAG_AVC420_ENABLED) != 0;
        if (set->version == RDPGFX_CAPVERSION_104)
            avc444 = (set->flags & RDPGFX_CAPS_FLAG_AVC_DISABLED) == 0;
    }
    return CHANNEL_RC_OK;
}

static void test_graphics_negotiation(void) {
    const SheprdrRDPOptions options = {.host = "127.0.0.1", .port = 3390, .width = 800, .height = 600};
    assert(configure(context->instance, &options));
    assert(freerdp_settings_get_bool(context->settings, FreeRDP_SupportGraphicsPipeline));

    // Feed the actual local GFX add-in a channel open and inspect its advertised capabilities.
    PDVC_PLUGIN_ENTRY load = WINPR_FUNC_PTR_CAST(freerdp_channels_load_static_addin_entry(
        RDPGFX_CHANNEL_NAME, NULL, NULL, FREERDP_ADDIN_CHANNEL_DYNAMIC), PDVC_PLUGIN_ENTRY);
    IDRDYNVC_ENTRY_POINTS entries = {.RegisterPlugin = register_plugin, .GetPlugin = get_plugin,
                                      .GetRdpSettings = get_settings, .GetRdpContext = get_context};
    assert(load && load(&entries) == CHANNEL_RC_OK && plugin);
    IWTSVirtualChannelManager manager = {.CreateListener = create_listener};
    assert(plugin->Initialize(plugin, &manager) == CHANNEL_RC_OK && incoming);
    RdpgfxClientContext *gfx = listener.pInterface;
    assert(gfx);
    gfx->CapsAdvertise = capture_caps;
    IWTSVirtualChannel channel = {0};
    IWTSVirtualChannelCallback *callback = NULL;
    BOOL accept = TRUE;
    assert(incoming->OnNewChannelConnection(incoming, &channel, NULL, &accept, &callback) == CHANNEL_RC_OK);
    assert(accept && callback && callback->OnOpen(callback) == CHANNEL_RC_OK);
    assert(avc420);
    assert(avc444);
    assert(callback->OnClose(callback) == CHANNEL_RC_OK);
    assert(plugin->Terminated(plugin) == CHANNEL_RC_OK);
}

static void test_account_forms(void) {
    const struct { const char *account, *user, *domain; } cases[] = {
        {"LAB\\fixture", "fixture", "LAB"},
        {".\\fixture", "fixture", "."},
        {"fixture@example.invalid", "fixture@example.invalid", ""},
        {"fixture", "fixture", ""},
    };
    for (size_t i = 0; i < ARRAYSIZE(cases); ++i) {
        const SheprdrRDPOptions options = {
            .host = "127.0.0.1", .port = 3391, .width = 800, .height = 600, .username = cases[i].account,
        };
        assert(configure(context->instance, &options));
        const char *user = freerdp_settings_get_string(context->settings, FreeRDP_Username);
        const char *domain = freerdp_settings_get_string(context->settings, FreeRDP_Domain);
        assert(user && strcmp(user, cases[i].user) == 0);
        assert(domain && strcmp(domain, cases[i].domain) == 0);
        assert(freerdp_settings_get_uint32(context->settings, FreeRDP_ServerPort) == options.port);
        assert(!freerdp_settings_get_bool(context->settings, FreeRDP_RdpSecurity));
        assert(!freerdp_settings_get_bool(context->settings, FreeRDP_IgnoreCertificate));
    }
}

int main(void) {
    freerdp *instance = freerdp_new();
    assert(instance && freerdp_context_new(instance));
    context = instance->context;
    test_graphics_negotiation();
    test_account_forms();
    freerdp_context_free(instance);
    freerdp_free(instance);
    return 0;
}
