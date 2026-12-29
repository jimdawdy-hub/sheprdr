// Drive the packaged FreeRDP sound channel with a local, synchronous peer.
#include "../rdp_session.c"
#include <freerdp/client/rdpsnd.h>
#include <freerdp/svc.h>
#include <winpr/cast.h>
#include <winpr/endian.h>
#undef NDEBUG
#include <assert.h>

static void *plugin;
static PCHANNEL_INIT_EVENT_EX_FN lifecycle;
static PCHANNEL_OPEN_EVENT_EX_FN receive;
static int confirmations;
static uint32_t first_rate;
static uint16_t format_count;

typedef struct {
    int packets;
    uint32_t rate;
    uint16_t channels;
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
        assert(length >= 42 && pdu[24] == WAVE_FORMAT_PCM);
        format_count = winpr_Data_Get_UINT16(pdu + 18);
        assert(length == 24 + 18 * format_count);
        first_rate = winpr_Data_Get_UINT32(pdu + 28);
        assert(pdu[8] == 0xff && pdu[9] == 0xff && pdu[10] == 0xff && pdu[11] == 0xff);
    }
    if (pdu[0] == SNDC_WAVECONFIRM) confirmations++;
    receive(plugin, id, CHANNEL_EVENT_WRITE_COMPLETE, completion, 0, 0, 0);
    return CHANNEL_RC_OK;
}

static void capture(void *context, const int16_t *samples, size_t count, uint32_t rate, uint16_t channels) {
    Capture *output = context;
    assert(rate == output->rate && channels == output->channels && count == 4);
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

static void test_audio_capture(uint32_t rate, BYTE channels, BYTE bits, const BYTE *data,
                               bool mute_left, bool offer_high_rate) {
    confirmations = 0;
    first_rate = 0;
    Capture output = {.rate = rate, .channels = channels, .expected = {16384, -8192, -7, 7}};
    if (bits == 8) {
        output.expected[2] = -32768;
        output.expected[3] = 32512;
    }
    SheprdrMedia *media = sheprdr_media_create();
    SheprdrMediaSession *microphone = mute_left ? sheprdr_media_connect(media, "office", 1) : NULL;
    assert(!mute_left || microphone);
    const SheprdrRDPOptions options = {
        .host = "127.0.0.1", .port = 3389, .width = 800, .height = 600,
        .audio = {.receive = capture, .context = &output},
        .microphone = microphone,
    };
    freerdp *instance = freerdp_new();
    assert(instance);
    instance->ContextSize = sizeof(SessionContext);
    assert(freerdp_context_new(instance));
    SheprdrRDPSession owner = {.instance = instance, .phase = SHEPRDR_RDP_READY, .audio = options.audio,
                               .microphone = microphone};
    if (microphone) assert(sheprdr_media_request(microphone, SHEPRDR_MICROPHONE, 5));
    ((SessionContext *)instance->context)->owner = &owner;
    assert(configure(instance, &options));
    rdpSettings *settings = instance->context->settings;
    assert(freerdp_settings_get_bool(settings, FreeRDP_AudioPlayback));
    assert(freerdp_settings_get_bool(settings, FreeRDP_AudioCapture) == (microphone != NULL));
    assert((freerdp_dynamic_channel_collection_find(settings, AUDIN_CHANNEL_NAME) != NULL) == (microphone != NULL));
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
    const BYTE align = channels * (bits / 8);
    BYTE formats[60] = {
        SNDC_FORMATS, 0, 38, 0, 0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0, 1,0, 0, 8,0, 0,
        WAVE_FORMAT_PCM,0, channels,0, 0,0,0,0, 0,0,0,0,
        align,0, bits,0, 0,0,
    };
    winpr_Data_Write_UINT32(formats + 28, rate);
    winpr_Data_Write_UINT32(formats + 32, rate * align);
    if (offer_high_rate) {
        memcpy(formats + 42, formats + 24, 18);
        formats[2] += 18;
        formats[18] = 2;
        winpr_Data_Write_UINT32(formats + 28, 192000);
        winpr_Data_Write_UINT32(formats + 32, 192000 * align);
    }
    const ULONG length = 4 + formats[2];
    receive(plugin, 1, CHANNEL_EVENT_DATA_RECEIVED, formats, length, length, CHANNEL_FLAG_ONLY);
    assert(first_rate == rate || (offer_high_rate && first_rate == 192000));
    // The server chooses format zero from the client's reply.
    const BYTE bytes = ARRAYSIZE(output.expected) * (bits / 8);
    BYTE wave[32] = {SNDC_WAVE2, 0, 12 + bytes, 0, 0,0, 0,0, 1};
    memcpy(wave + 16, data, bytes);
    if (mute_left) {
        BYTE volume[] = {SNDC_SETVOLUME, 0, 4, 0, 0, 0, 0xff, 0xff};
        receive(plugin, 1, CHANNEL_EVENT_DATA_RECEIVED, volume, sizeof(volume), sizeof(volume), CHANNEL_FLAG_ONLY);
        output.expected[0] = output.expected[2] = 0;
    }
    receive(plugin, 1, CHANNEL_EVENT_DATA_RECEIVED, wave, 16 + bytes, 16 + bytes, CHANNEL_FLAG_ONLY);
    assert(confirmations == 2);
    assert(output.packets == 1);
    assert(format_count == 1 && first_rate == rate);
    lifecycle(plugin, &owner, CHANNEL_EVENT_DISCONNECTED, NULL, 0);
    lifecycle(plugin, &owner, CHANNEL_EVENT_TERMINATED, NULL, 0);
    test_transport_exit_stops_audio(&owner);
    if (microphone) {
        assert(!sheprdr_media_status(microphone, SHEPRDR_MICROPHONE).grant);
        assert(!sheprdr_media_request(microphone, SHEPRDR_MICROPHONE, 5));
    }
    freerdp_context_free(instance);
    freerdp_free(instance);
    sheprdr_media_session_destroy(microphone);
    sheprdr_media_destroy(media);
}

int main(void) {
    register_addins();
    assert(registered_addins);
    const BYTE pcm16[] = {0,0x40, 0,0xe0, 0xf9,0xff, 7,0};
    test_audio_capture(48000, 2, 16, pcm16, false, false);
    test_audio_capture(48000, 2, 16, pcm16, true, false);
    test_audio_capture(48000, 2, 8, (BYTE[]){192, 96, 0, 255}, false, false);
    test_audio_capture(48000, 2, 24, (BYTE[]){1,0,0x40, 2,0,0xe0, 3,0xf9,0xff, 4,7,0}, false, false);
    test_audio_capture(48000, 2, 32, (BYTE[]){1,2,0,0x40, 2,3,0,0xe0, 3,4,0xf9,0xff, 4,5,7,0}, false, false);
    test_audio_capture(48000, 2, 16, pcm16, false, true);
    test_audio_capture(44100, 1, 16, pcm16, false, true);
    return 0;
}
