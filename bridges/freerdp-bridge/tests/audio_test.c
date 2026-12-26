// Drive the packaged FreeRDP sound channel with a local, synchronous peer.
#include "../rdp_session.c"
#include <freerdp/client/rdpsnd.h>
#include <freerdp/svc.h>
#include <winpr/cast.h>
#undef NDEBUG
#include <assert.h>

static void *plugin;
static PCHANNEL_INIT_EVENT_EX_FN lifecycle;
static PCHANNEL_OPEN_EVENT_EX_FN receive;
static int confirmations;

typedef struct {
    int packets;
    int16_t expected[4];
} Capture;

static UINT VCAPITYPE initialize(void *user, void *context, void *handle, PCHANNEL_DEF channels,
                                int count, ULONG version, PCHANNEL_INIT_EVENT_EX_FN callback) {
    assert(!context && handle && version == VIRTUAL_CHANNEL_VERSION_WIN2000);
    assert(count == 1 && !strcmp(channels[0].name, RDPSND_CHANNEL_NAME));
    plugin = user;
    lifecycle = callback;
    return CHANNEL_RC_OK;
}

static UINT VCAPITYPE open_channel(void *handle, DWORD *id, char *name, PCHANNEL_OPEN_EVENT_EX_FN callback) {
    assert(handle && !strcmp(name, RDPSND_CHANNEL_NAME));
    *id = 1;
    receive = callback;
    return CHANNEL_RC_OK;
}

static UINT VCAPITYPE close_channel(void *handle, DWORD id) {
    assert(handle && id == 1);
    return CHANNEL_RC_OK;
}

static UINT VCAPITYPE write_channel(void *handle, DWORD id, void *data, ULONG length, void *completion) {
    assert(handle && id == 1 && length > 0);
    const BYTE *pdu = data;
    if (pdu[0] == SNDC_FORMATS) {
        assert(length == 42 && pdu[18] == 1 && pdu[24] == WAVE_FORMAT_PCM);
        assert(pdu[8] == 0xff && pdu[9] == 0xff && pdu[10] == 0xff && pdu[11] == 0xff);
    }
    if (pdu[0] == SNDC_WAVECONFIRM) confirmations++;
    receive(plugin, id, CHANNEL_EVENT_WRITE_COMPLETE, completion, 0, 0, 0);
    return CHANNEL_RC_OK;
}

static void capture(void *context, const int16_t *samples, size_t count, uint32_t rate, uint16_t channels) {
    Capture *output = context;
    assert(rate == 48000 && channels == 2 && count == 4);
    assert(!memcmp(samples, output->expected, sizeof(output->expected)));
    output->packets++;
}

static void ended(void *context, const int16_t *samples, size_t count, uint32_t rate, uint16_t channels) {
    assert(!samples && !count && !rate && !channels);
    ++*(int *)context;
}

static void test_transport_exit_stops_audio(SheprdrRDPSession *session) {
    int stops = 0;
    session->audio = (SheprdrRDPAudio){.receive = ended, .context = &stops};
    session->frames = sheprdr_frame_store_create();
    assert(session->frames);
    atomic_store(&session->stopping, true); // Never attempt a connection.
    transport_worker(session);
    assert(stops == 1);
    sheprdr_frame_store_destroy(session->frames);
}

static void test_audio_capture(bool mute_left, BYTE bits, const BYTE *data) {
    confirmations = 0;
    Capture output = {.expected = {16384, -8192, -7, 7}};
    if (bits == 8) {
        output.expected[2] = -32768;
        output.expected[3] = 32512;
    }
    const SheprdrRDPOptions options = {
        .host = "127.0.0.1", .port = 3389, .width = 800, .height = 600,
        .audio = {.receive = capture, .context = &output},
    };
    freerdp *instance = freerdp_new();
    assert(instance);
    instance->ContextSize = sizeof(SessionContext);
    assert(freerdp_context_new(instance));
    SheprdrRDPSession owner = {.instance = instance, .phase = SHEPRDR_RDP_READY, .audio = options.audio};
    ((SessionContext *)instance->context)->owner = &owner;
    assert(configure(instance, &options));
    rdpSettings *settings = instance->context->settings;
    assert(freerdp_settings_get_bool(settings, FreeRDP_AudioPlayback));
    assert(!freerdp_settings_get_bool(settings, FreeRDP_AudioCapture));
    assert(!freerdp_settings_get_bool(settings, FreeRDP_RemoteConsoleAudio));
    assert(freerdp_settings_set_bool(settings, FreeRDP_SynchronousStaticChannels, TRUE));
    ADDIN_ARGV *args = freerdp_static_channel_collection_find(settings, RDPSND_CHANNEL_NAME);
    const ADDIN_ARGV *dynamic = freerdp_dynamic_channel_collection_find(settings, RDPSND_CHANNEL_NAME);
    assert(args && args->argc > 1 && !strcmp(args->argv[1], "sys:sheprdr"));
    assert(dynamic && dynamic->argc > 1 && !strcmp(dynamic->argv[1], args->argv[1]));
    const DWORD flags = FREERDP_ADDIN_CHANNEL_STATIC | FREERDP_ADDIN_CHANNEL_ENTRYEX;
    assert(freerdp_load_channel_addin_entry(RDPSND_CHANNEL_NAME, "sheprdr", NULL, flags));
    assert(freerdp_load_channel_addin_entry(RDPSND_CHANNEL_NAME, "sheprdr", NULL, FREERDP_ADDIN_CHANNEL_DYNAMIC));
    PVIRTUALCHANNELENTRYEX load = WINPR_FUNC_PTR_CAST(
        freerdp_load_channel_addin_entry(RDPSND_CHANNEL_NAME, NULL, NULL, flags), PVIRTUALCHANNELENTRYEX);
    CHANNEL_ENTRY_POINTS_FREERDP_EX entries = {
        .cbSize = sizeof(entries), .MagicNumber = FREERDP_CHANNEL_MAGIC_NUMBER,
        .pExtendedData = args, .context = instance->context,
        .pVirtualChannelInitEx = initialize, .pVirtualChannelOpenEx = open_channel,
        .pVirtualChannelWriteEx = write_channel, .pVirtualChannelCloseEx = close_channel,
    };
    assert(load && load((PCHANNEL_ENTRY_POINTS_EX)&entries, &owner));
    lifecycle(plugin, &owner, CHANNEL_EVENT_INITIALIZED, NULL, 0);
    lifecycle(plugin, &owner, CHANNEL_EVENT_CONNECTED, NULL, 0);
    const BYTE align = bits / 4; // Two channels per frame.
    const uint32_t byte_rate = 48000 * align;
    BYTE formats[] = {
        SNDC_FORMATS, 0, 38, 0, 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0, 1,0, 0, 8,0, 0,
        WAVE_FORMAT_PCM,0, 2,0, 0x80,0xbb,0,0, byte_rate, byte_rate >> 8, byte_rate >> 16, 0,
        align,0, bits,0, 0,0,
    };
    BYTE wave[32] = {SNDC_WAVE2, 0, 12 + 2 * align, 0, 0,0, 0,0, 1};
    memcpy(wave + 16, data, 2 * align);
    receive(plugin, 1, CHANNEL_EVENT_DATA_RECEIVED, formats, sizeof(formats), sizeof(formats), CHANNEL_FLAG_ONLY);
    if (mute_left) {
        BYTE volume[] = {SNDC_SETVOLUME, 0, 4, 0, 0, 0, 0xff, 0xff};
        receive(plugin, 1, CHANNEL_EVENT_DATA_RECEIVED, volume, sizeof(volume), sizeof(volume), CHANNEL_FLAG_ONLY);
        output.expected[0] = output.expected[2] = 0;
    }
    receive(plugin, 1, CHANNEL_EVENT_DATA_RECEIVED, wave, 16 + 2 * align, 16 + 2 * align, CHANNEL_FLAG_ONLY);
    assert(output.packets == 1 && confirmations == 2);
    lifecycle(plugin, &owner, CHANNEL_EVENT_DISCONNECTED, NULL, 0);
    lifecycle(plugin, &owner, CHANNEL_EVENT_TERMINATED, NULL, 0);
    test_transport_exit_stops_audio(&owner);
    freerdp_context_free(instance);
    freerdp_free(instance);
}

int main(void) {
    register_addins();
    assert(registered_addins);
    const BYTE stereo[] = {0,0x40, 0,0xe0, 0xf9,0xff, 7,0};
    test_audio_capture(false, 16, stereo);
    test_audio_capture(true, 16, stereo);
    test_audio_capture(false, 8, (BYTE[]){192, 96, 0, 255});
    test_audio_capture(false, 24, (BYTE[]){1,0,0x40, 2,0,0xe0, 3,0xf9,0xff, 4,7,0});
    test_audio_capture(false, 32, (BYTE[]){1,2,0,0x40, 2,3,0,0xe0, 3,4,0xf9,0xff, 4,5,7,0});
    return 0;
}
