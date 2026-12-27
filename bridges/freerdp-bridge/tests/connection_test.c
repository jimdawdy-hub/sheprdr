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

static void test_security_offer_matches_discovery(void) {
    const SheprdrRDPOptions options = {.host = "127.0.0.1", .port = 3389, .width = 800, .height = 600};
    assert(configure(context->instance, &options));
    assert(freerdp_settings_get_bool(context->settings, FreeRDP_TlsSecurity));
    assert(freerdp_settings_get_bool(context->settings, FreeRDP_NlaSecurity));
    assert(!freerdp_settings_get_bool(context->settings, FreeRDP_RdpSecurity));
    assert(!freerdp_settings_get_bool(context->settings, FreeRDP_ExtSecurity));
    // A password needs a first-use fingerprint even when the system trusts the issuer.
    SheprdrRDPOptions login = options;
    login.username = "fixture";
    login.password = "test-only";
    assert(configure(context->instance, &login));
    assert(freerdp_settings_get_bool(context->settings, FreeRDP_ExternalCertificateManagement));
    // The Linux tile always asks before first use, even for a trusted CA.
    assert(configure_tile(context->instance, &options));
    assert(freerdp_settings_get_bool(context->settings, FreeRDP_ExternalCertificateManagement));
    assert(!freerdp_settings_get_bool(context->settings, FreeRDP_RedirectClipboard));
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

static UINT accept_text(CliprdrClientContext *channel, const CLIPRDR_FORMAT_LIST *list) {
    (void)channel;
    assert(list->numFormats == 1 && list->formats[0].formatId == SHEPRDR_RDP_CLIPBOARD_TEXT);
    return CHANNEL_RC_OK;
}

static UINT check_late_reply(CliprdrClientContext *channel, const CLIPRDR_FORMAT_DATA_RESPONSE *reply) {
    (void)channel;
    assert(!reply->requestedFormatData && reply->common.dataLen == 0);
    return CHANNEL_RC_OK;
}

static void test_disconnect_while_paste_retains_session(void) {
    SheprdrRDPSession session = {
        .input_lock = PTHREAD_MUTEX_INITIALIZER, .clipboard.lock = PTHREAD_MUTEX_INITIALIZER,
        .wake = CreateEvent(NULL, TRUE, FALSE, NULL),
    };
    assert(session.wake);
    atomic_init(&session.phase, SHEPRDR_RDP_READY);
    atomic_init(&session.stopping, false);
    session.clipboard.stopping = &session.stopping;
    CliprdrClientContext channel = {.ClientFormatList = accept_text, .ClientFormatDataResponse = check_late_reply};
    rdp_clipboard_attach(&session.clipboard, &channel);
    session.clipboard.ready = true;
    const BYTE text[] = {'a', 0, 0, 0};
    assert(sheprdr_rdp_offer_text(&session, text, sizeof(text)));
    const CLIPRDR_FORMAT_LIST_RESPONSE ack = {.common.msgFlags = CB_RESPONSE_OK};
    assert(channel.ServerFormatListResponse(&channel, &ack) == CHANNEL_RC_OK);
    assert(sheprdr_rdp_paste_keys(&session, false));
    assert(sheprdr_rdp_key(&session, 0x1e, true, false));
    assert(ResetEvent(session.wake));

    // The paste owns the handle and a channel callback still holds the lock.
    pthread_mutex_lock(&session.clipboard.lock);
    sheprdr_rdp_begin_stop(&session);
    assert(WaitForSingleObject(session.wake, 0) == WAIT_OBJECT_0);
    assert(sheprdr_rdp_paste_result(&session) == SHEPRDR_PASTE_FAILED);
    assert(!sheprdr_rdp_paste_data_sent(&session) && !sheprdr_rdp_paste_keys(&session, false));
    sheprdr_rdp_cancel_paste(&session);
    pthread_mutex_unlock(&session.clipboard.lock);
    const CLIPRDR_FORMAT_DATA_REQUEST request = {.requestedFormatId = SHEPRDR_RDP_CLIPBOARD_TEXT};
    assert(channel.ServerFormatDataRequest(&channel, &request) == CHANNEL_RC_OK);
    assert(!sheprdr_rdp_key(&session, 0x1e, true, false));
    InputEvent event;
    assert(!take_input(&session, &event));

    rdp_clipboard_detach(&session.clipboard);
    CloseHandle(session.wake);
    pthread_mutex_destroy(&session.input_lock);
    pthread_mutex_destroy(&session.clipboard.lock);
}

int main(void) {
    test_disconnect_while_paste_retains_session();
    freerdp *instance = freerdp_new();
    assert(instance && freerdp_context_new(instance));
    context = instance->context;
    test_security_offer_matches_discovery();
    test_graphics_negotiation();
    test_account_forms();
    freerdp_context_free(instance);
    freerdp_free(instance);
    return 0;
}
