#include "media_peer.h"
#include "../rdp_audin.h"
#include <freerdp/channels/rdpecam.h>

// A build with no system input providers would otherwise return NULL
// even if the application accidentally asked FreeRDP to load one.
static PVIRTUALCHANNELENTRY checked_addin(LPCSTR name, LPCSTR subsystem, LPCSTR type, DWORD flags) {
    assert(!subsystem || strcmp(name, AUDIN_CHANNEL_NAME));
    assert(!subsystem || strcmp(name, RDPECAM_CHANNEL_NAME));
    return freerdp_channels_load_static_addin_entry(name, subsystem, type, flags);
}

#define freerdp_channels_load_static_addin_entry checked_addin
#include "../rdp_session.c"
#undef freerdp_channels_load_static_addin_entry

typedef struct {
    SheprdrRDPSession owner;
    Peer peer;
    PeerListener input;
    PeerChannel channel;
} Guest;

static void connect_guest(Guest *guest, SheprdrMedia *media, const char *tile) {
    SheprdrRDPSession *owner = &guest->owner;
    owner->microphone = sheprdr_media_connect(media, tile, 1);
    owner->instance = freerdp_new();
    owner->wake = CreateEvent(NULL, TRUE, FALSE, NULL);
    assert(owner->microphone && owner->instance && owner->wake);
    owner->instance->ContextSize = sizeof(SessionContext);
    assert(freerdp_context_new(owner->instance));
    guest->peer.context = owner->instance->context;
    ((SessionContext *)guest->peer.context)->owner = owner;
    atomic_init(&owner->phase, SHEPRDR_RDP_READY);
    atomic_init(&owner->stopping, false);
    const SheprdrRDPOptions options = {.host = "localhost", .port = 3389, .width = 800,
        .height = 600, .microphone = owner->microphone};
    assert(configure(owner->instance, &options));
    rdpSettings *settings = guest->peer.context->settings;
    assert(freerdp_client_load_addins(guest->peer.context->channels, settings));
    assert(freerdp_settings_get_bool(settings, FreeRDP_AudioCapture));
    assert(!freerdp_dynamic_channel_collection_find(settings, RDPECAM_CHANNEL_NAME));
    assert(freerdp_settings_get_bool(settings, FreeRDP_SynchronousDynamicChannels));
    const ADDIN_ARGV *args = freerdp_dynamic_channel_collection_find(settings, AUDIN_CHANNEL_NAME);
    assert(args && args->argc == 3 && !strcmp(args->argv[1], "sys:sheprdr") &&
           !strcmp(args->argv[2], "format:1"));
    PDVC_PLUGIN_ENTRY load = WINPR_FUNC_PTR_CAST(freerdp_load_channel_addin_entry(
        AUDIN_CHANNEL_NAME, NULL, NULL, FREERDP_ADDIN_CHANNEL_DYNAMIC), PDVC_PLUGIN_ENTRY);
    peer_load(&guest->peer, load, args->argc, args->argv);
    guest->input.manager.CreateListener = peer_listen;
    guest->input.expected_name = AUDIN_DVC_CHANNEL_NAME;
    IWTSPlugin *plugin = guest->peer.plugin;
    assert(plugin->Initialize(plugin, &guest->input.manager) == CHANNEL_RC_OK);
    PeerChannel *channel = &guest->channel;
    peer_open(&guest->input, channel);
    BYTE version[] = {1, 2, 0, 0, 0};
    assert(peer_send(channel, version, sizeof(version)) == CHANNEL_RC_OK);
    assert(channel->size == sizeof(version) && !memcmp(channel->data, version, sizeof(version)));
}

static void open_mono(Guest *guest) {
    PeerChannel *channel = &guest->channel;
    // MS-RDPEAI version 2. Offer 48 kHz and 16 kHz mono, 16-bit PCM.
    BYTE formats[] = {2, 2,0,0,0, 45,0,0,0,
        1,0, 1,0, 0x80,0xbb,0,0, 0,0x77,1,0, 2,0, 16,0, 0,0,
        1,0, 1,0, 0x80,0x3e,0,0, 0,0x7d,0,0, 2,0, 16,0, 0,0};
    assert(peer_send(channel, formats, sizeof(formats)) == CHANNEL_RC_OK);
    assert(channel->size == sizeof(formats) && !memcmp(channel->data, formats, sizeof(formats)));
    BYTE open[] = {3, 4,0,0,0, 0,0,0,0};
    assert(peer_send(channel, open, sizeof(open)) == CHANNEL_RC_OK);
    assert(channel->size == 5 && !memcmp(channel->data, (BYTE[]){4,0,0,0,0}, 5));
    assert(guest->owner.mic.format.nSamplesPerSec == 48000 && guest->owner.mic.frames == 4);
    assert(sheprdr_media_status(guest->owner.microphone, SHEPRDR_MICROPHONE).state == SHEPRDR_MEDIA_OFF);
}

static void disconnect_guest(Guest *guest) {
    peer_close(&guest->channel);
    assert(rdp_audin_service(&guest->owner.mic, 100) == INFINITE);
    IWTSPlugin *plugin = guest->peer.plugin;
    assert(plugin->Terminated(plugin) == CHANNEL_RC_OK);
    // FreeRDP unloads the other configured add-ins during disconnect.
    assert(freerdp_disconnect(guest->owner.instance));
    freerdp_context_free(guest->owner.instance);
    freerdp_free(guest->owner.instance);
    CloseHandle(guest->owner.wake);
    sheprdr_media_session_destroy(guest->owner.microphone);
}

static const BYTE silence[8] = {0};
static const BYTE samples[8] = {1,2,3,4,5,6,7,8};

static void expect_audio(Guest *guest, uint64_t now, const BYTE *expected) {
    PeerChannel *channel = &guest->channel;
    unsigned before = channel->writes;
    assert(rdp_audin_service(&guest->owner.mic, now) > 0);
    if (!expected) {
        assert(channel->writes == before);
        return;
    }
    assert(channel->writes == before + 2 && channel->size == 9 && channel->data[0] == 6);
    assert(!memcmp(channel->data + 1, expected, 8));
}

static void stereo_only(SheprdrMedia *media, const char *tile, uint16_t frames) {
    Guest guest = {0};
    connect_guest(&guest, media, tile);
    PeerChannel *channel = &guest.channel;
    BYTE formats[] = {2, 1,0,0,0, 27,0,0,0,
        1,0, 2,0, 0x44,0xac,0,0, 0x10,0xb1,2,0, 4,0, 16,0, 0,0};
    assert(peer_send(channel, formats, sizeof(formats)) == CHANNEL_RC_OK);
    assert(channel->size == sizeof(formats) && !memcmp(channel->data, formats, sizeof(formats)));
    BYTE open[] = {3, (BYTE)frames, (BYTE)(frames >> 8),0,0, 0,0,0,0};
    assert(peer_send(channel, open, sizeof(open)) == CHANNEL_RC_OK);
    RDPAudin *mic = &guest.owner.mic;
    assert(mic->format.nSamplesPerSec == 44100 && mic->format.nChannels == 1 && mic->frames == frames);
    assert(mic->format.nAvgBytesPerSec == 88200);
    unsigned initial = channel->writes;
    DWORD interval = (frames * 1000u + 44099u) / 44100u;
    assert(rdp_audin_service(mic, 50) == interval);
    assert(channel->writes == initial + 2);
    assert(rdp_audin_service(mic, 51) == interval - 1);
    assert(channel->writes == initial + 2);
    SheprdrMediaSession *session = guest.owner.microphone;
    uint64_t grant = sheprdr_media_request(session, SHEPRDR_MICROPHONE, 1);
    assert(sheprdr_media_permission(session, SHEPRDR_MICROPHONE, grant, true));
    SheprdrMediaStatus source = sheprdr_media_status(session, SHEPRDR_MICROPHONE);
    assert(source.capture && source.rate == 44100 && source.frames == frames);
    BYTE mono[4096];
    for (size_t i = 0; i < sizeof(mono); ++i) mono[i] = (BYTE)i;
    assert(sheprdr_media_submit(session, SHEPRDR_MICROPHONE, source.capture, mono, 2u * frames, 100));
    assert(rdp_audin_service(mic, 101) > 0);
    assert(channel->size == 1 + 4u * frames && channel->data[0] == 6);
    for (size_t i = 0; i < frames; ++i) {
        assert(!memcmp(channel->data + 1 + 4 * i, mono + 2 * i, 2));
        assert(!memcmp(channel->data + 3 + 4 * i, mono + 2 * i, 2));
    }
    assert(sheprdr_media_stop(session, SHEPRDR_MICROPHONE, grant));
    assert(!sheprdr_media_status(session, SHEPRDR_MICROPHONE).capture);
    assert(rdp_audin_service(mic, 102) > 0);
    assert(channel->size == 1 + 4u * frames && channel->data[0] == 6);
    for (size_t i = 1; i < channel->size; ++i) assert(!channel->data[i]);
    disconnect_guest(&guest);
}

static UINT failed_write(IWTSVirtualChannel *channel, ULONG size, const BYTE *data, void *reserved) {
    (void)channel; (void)size; (void)data; (void)reserved;
    return CHANNEL_RC_NOT_OPEN;
}

static void yield_after_eight_packets(SheprdrMedia *media) {
    Guest guest = {0};
    connect_guest(&guest, media, "burst");
    open_mono(&guest);
    SheprdrMediaSession *session = guest.owner.microphone;
    uint64_t grant = sheprdr_media_request(session, SHEPRDR_MICROPHONE, 1);
    assert(sheprdr_media_permission(session, SHEPRDR_MICROPHONE, grant, true));
    uint64_t capture = sheprdr_media_status(session, SHEPRDR_MICROPHONE).capture;
    int16_t burst[9 * 4] = {0};
    memcpy(&burst[8 * 4], samples, sizeof(samples));
    assert(sheprdr_rdp_submit_microphone(&guest.owner, capture, burst, 9 * 4, 10));
    unsigned before = guest.channel.writes;
    assert(rdp_audin_service(&guest.owner.mic, 10) == 0);
    assert(guest.channel.writes == before + 8 * 2);
    expect_audio(&guest, 11, samples);
    disconnect_guest(&guest);
}

static void send_on_arrival(SheprdrMedia *media) {
    Guest guest = {0};
    connect_guest(&guest, media, "live");
    open_mono(&guest);
    RDPAudin *mic = &guest.owner.mic;
    SheprdrMediaSession *session = guest.owner.microphone;
    assert(mic->device.Open(&mic->device, mic->receive, mic->receiver) == ERROR_INVALID_DATA);
    uint64_t grant = sheprdr_media_request(session, SHEPRDR_MICROPHONE, 1);
    assert(sheprdr_media_permission(session, SHEPRDR_MICROPHONE, grant, true));
    SheprdrMediaStatus status = sheprdr_media_status(session, SHEPRDR_MICROPHONE);
    assert(status.capture && status.rate == 48000 && status.frames == 4);
    unsigned before = guest.channel.writes;
    assert(rdp_audin_service(mic, 10) > 0);
    assert(guest.channel.writes == before);
    int16_t input[4];
    memcpy(input, samples, sizeof(input));
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_TIMEOUT);
    atomic_store(&guest.owner.phase, SHEPRDR_RDP_CONNECTING);
    assert(!sheprdr_rdp_submit_microphone(&guest.owner, status.capture, input, 4, 11));
    atomic_store(&guest.owner.phase, SHEPRDR_RDP_READY);
    atomic_store(&guest.owner.stopping, true);
    assert(!sheprdr_rdp_submit_microphone(&guest.owner, status.capture, input, 4, 11));
    atomic_store(&guest.owner.stopping, false);
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_TIMEOUT);
    assert(!sheprdr_rdp_submit_microphone(&guest.owner, status.capture, input, SIZE_MAX, 11));
    assert(sheprdr_rdp_submit_microphone(&guest.owner, status.capture, input, 4, 11));
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_OBJECT_0);
    ResetEvent(guest.owner.wake);
    assert(sheprdr_media_submit(session, SHEPRDR_MICROPHONE, status.capture, samples, 8, 12));
    assert(rdp_audin_service(mic, 13) > 0);
    assert(guest.channel.writes == before + 4 && !memcmp(guest.channel.data + 1, samples, 8));
    assert(rdp_audin_service(mic, 14) > 0);
    assert(guest.channel.writes == before + 4);
    assert(sheprdr_media_stop(session, SHEPRDR_MICROPHONE, grant));
    assert(rdp_audin_service(mic, 15) > 0);
    assert(guest.channel.writes == before + 6 && !memcmp(guest.channel.data + 1, silence, 8));
    grant = sheprdr_media_request(session, SHEPRDR_MICROPHONE, 2);
    assert(sheprdr_media_permission(session, SHEPRDR_MICROPHONE, grant, true));
    status = sheprdr_media_status(session, SHEPRDR_MICROPHONE);
    assert(sheprdr_media_submit(session, SHEPRDR_MICROPHONE, status.capture, samples, 8, 16));
    guest.channel.channel.Write = failed_write;
    assert(rdp_audin_service(mic, 16) == INFINITE);
    assert(!mic->open && !mic->frames && !mic->receive && !mic->receiver);
    assert(rdp_audin_service(mic, 17) == INFINITE);
    status = sheprdr_media_status(session, SHEPRDR_MICROPHONE);
    assert(status.unavailable && status.state == SHEPRDR_MEDIA_OFF);
    assert(!sheprdr_media_request(session, SHEPRDR_MICROPHONE, 1));
    assert(atomic_load(&guest.owner.phase) == SHEPRDR_RDP_READY);
    // The guest may reopen the channel. A failed write cannot restore consent.
    guest.channel.channel.Write = peer_write;
    BYTE reopen[] = {3, 4,0,0,0, 0,0,0,0};
    assert(peer_send(&guest.channel, reopen, sizeof(reopen)) == CHANNEL_RC_OK);
    status = sheprdr_media_status(session, SHEPRDR_MICROPHONE);
    assert(!status.unavailable && !status.grant && !status.capture);
    expect_audio(&guest, 17, silence);
    grant = sheprdr_media_request(session, SHEPRDR_MICROPHONE, 2);
    assert(sheprdr_media_permission(session, SHEPRDR_MICROPHONE, grant, true));
    status = sheprdr_media_status(session, SHEPRDR_MICROPHONE);
    assert(status.capture && sheprdr_rdp_submit_microphone(&guest.owner, status.capture, input, 4, 18));
    expect_audio(&guest, 18, samples);
    assert(sheprdr_media_request(session, SHEPRDR_CAMERA, 1));
    sheprdr_rdp_begin_stop(&guest.owner);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).grant);
    assert(!sheprdr_rdp_submit_microphone(&guest.owner, status.capture, input, 4, 16));
    disconnect_guest(&guest);
}

int main(void) {
    if (!load_addin(RDPECAM_CHANNEL_NAME, NULL, NULL, FREERDP_ADDIN_CHANNEL_DYNAMIC)) {
        fprintf(stderr, "Missing the application camera channel in the RDP bridge\n");
        abort();
    }
    assert(load_addin(RDPECAM_CHANNEL_NAME, "sheprdr", NULL, 0));
    assert(!load_addin(RDPECAM_CHANNEL_NAME, "avfoundation", NULL, 0));
    assert(!load_addin(RDPECAM_CHANNEL_NAME, "v4l", NULL, 0));
    assert(load_addin(AUDIN_CHANNEL_NAME, "sheprdr", NULL, 0));
    assert(!load_addin(AUDIN_CHANNEL_NAME, "mac", NULL, 0));
    assert(!load_addin(AUDIN_CHANNEL_NAME, "pulse", NULL, 0));
    assert(freerdp_register_addin_provider(load_addin, 0) == CHANNEL_RC_OK);
    SheprdrMedia *media = sheprdr_media_create();
    yield_after_eight_packets(media);
    send_on_arrival(media);
    stereo_only(media, "windows", 441);
    stereo_only(media, "xrdp", 2048);
    Guest office = {0}, other = {0};
    connect_guest(&office, media, "office");
    connect_guest(&other, media, "other");
    open_mono(&office);
    open_mono(&other);
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    SheprdrMediaSession *session = office.owner.microphone;
    assert(!sheprdr_media_status(session, mic).capture);
    expect_audio(&office, 80, silence);
    uint64_t grant = sheprdr_media_request(session, mic, 1);
    expect_audio(&office, 81, silence);
    assert(sheprdr_media_permission(session, mic, grant, false));
    expect_audio(&office, 82, silence);
    grant = sheprdr_media_request(session, mic, 1);
    assert(sheprdr_media_permission(session, mic, grant, true));
    SheprdrMediaStatus source = sheprdr_media_status(session, mic);
    assert(source.rate == 48000 && source.frames == 4);
    uint64_t capture = source.capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 0));
    expect_audio(&office, 100, NULL);
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 90));
    expect_audio(&other, 100, silence);
    expect_audio(&office, 100, samples);
    expect_audio(&office, 100, NULL);

    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 95));
    assert(sheprdr_media_stop(session, mic, grant));
    expect_audio(&office, 100, silence);
    grant = sheprdr_media_request(session, mic, 1);
    assert(sheprdr_media_permission(session, mic, grant, true));
    assert(!sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 99));
    capture = sheprdr_media_status(session, mic).capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 99));
    expect_audio(&office, 100, samples);

    BYTE change[] = {7, 1,0,0,0};
    assert(peer_send(&office.channel, change, sizeof(change)) == CHANNEL_RC_OK);
    source = sheprdr_media_status(session, mic);
    assert(source.rate == 16000 && source.frames == 4 && source.capture != capture);
    assert(!sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 100));
    capture = source.capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, 2, 100));
    expect_audio(&office, 100, NULL);
    assert(sheprdr_media_submit(session, mic, capture, samples + 2, sizeof(samples) - 2, 100));
    expect_audio(&office, 100, samples);

    BYTE oversized[] = {3, 0xc1,0x12,0,0, 0,0,0,0}; // 4,801 frames at 48 kHz
    assert(peer_send(&office.channel, oversized, sizeof(oversized)) != CHANNEL_RC_OK);
    assert(sheprdr_media_status(session, mic).state == SHEPRDR_MEDIA_OFF);
    assert(sheprdr_media_status(session, mic).unavailable);
    assert(rdp_audin_service(&office.owner.mic, 100) == INFINITE);
    disconnect_guest(&office);
    session = other.owner.microphone;
    grant = sheprdr_media_request(session, mic, 1);
    assert(sheprdr_media_permission(session, mic, grant, true));
    capture = sheprdr_media_status(session, mic).capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 100));
    SheprdrMediaSession *replacement = sheprdr_media_connect(media, "other", 2);
    assert(replacement && sheprdr_media_status(replacement, mic).state == SHEPRDR_MEDIA_OFF);
    expect_audio(&other, 101, silence);
    BYTE reopen[] = {3, 4,0,0,0, 0,0,0,0};
    assert(peer_send(&other.channel, reopen, sizeof(reopen)) != CHANNEL_RC_OK);
    assert(rdp_audin_service(&other.owner.mic, 100) == INFINITE);
    disconnect_guest(&other);
    sheprdr_media_session_destroy(replacement);
    sheprdr_media_destroy(media);
    return 0;
}
