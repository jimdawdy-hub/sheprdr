#include "media_peer.h"
#include "../rdp_audin.h"

typedef struct {
    rdpContext base;
    SheprdrMediaSession *session;
    RDPAudin mic;
} InputContext;

static UINT VCAPITYPE microphone_entry(PFREERDP_AUDIN_DEVICE_ENTRY_POINTS entry) {
    InputContext *context = (InputContext *)entry->rdpcontext;
    return rdp_audin_register(entry, &context->mic, context->session);
}

static PVIRTUALCHANNELENTRY load_addin(LPCSTR name, LPCSTR subsystem, LPCSTR type, DWORD flags) {
    if (subsystem && !strcmp(name, AUDIN_CHANNEL_NAME)) {
        assert(!strcmp(subsystem, "sheprdr"));
        return WINPR_FUNC_PTR_CAST(&microphone_entry, PVIRTUALCHANNELENTRY);
    }
    return freerdp_channels_load_static_addin_entry(name, subsystem, type, flags);
}

typedef struct {
    InputContext context;
    Peer peer;
    PeerListener input;
    PeerChannel channel;
} Guest;

static void connect_guest(Guest *guest, SheprdrMedia *media, const char *tile) {
    static char *args[] = {AUDIN_CHANNEL_NAME, "sys:sheprdr", "format:1"};
    guest->context.session = sheprdr_media_connect(media, tile, 1);
    assert(guest->context.session);
    guest->peer.context = &guest->context.base;
    PDVC_PLUGIN_ENTRY load = WINPR_FUNC_PTR_CAST(freerdp_load_channel_addin_entry(
        AUDIN_CHANNEL_NAME, NULL, NULL, FREERDP_ADDIN_CHANNEL_DYNAMIC), PDVC_PLUGIN_ENTRY);
    peer_load(&guest->peer, load, ARRAYSIZE(args), args);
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
    assert(guest->context.mic.format.nSamplesPerSec == 48000 && guest->context.mic.frames == 4);
    assert(sheprdr_media_status(guest->context.session, SHEPRDR_MICROPHONE).state == SHEPRDR_MEDIA_OFF);
}

static void disconnect_guest(Guest *guest) {
    peer_close(&guest->channel);
    assert(rdp_audin_send(&guest->context.mic, 100) == CHANNEL_RC_BAD_CHANNEL_HANDLE);
    IWTSPlugin *plugin = guest->peer.plugin;
    assert(plugin->Terminated(plugin) == CHANNEL_RC_OK);
    sheprdr_media_session_destroy(guest->context.session);
}

static const BYTE silence[8] = {0};
static const BYTE samples[8] = {1,2,3,4,5,6,7,8};

static void expect_audio(Guest *guest, const BYTE *expected) {
    PeerChannel *channel = &guest->channel;
    unsigned before = channel->writes;
    assert(rdp_audin_send(&guest->context.mic, 100) == CHANNEL_RC_OK);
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
    RDPAudin *mic = &guest.context.mic;
    assert(mic->format.nSamplesPerSec == 44100 && mic->format.nChannels == 1 && mic->frames == frames);
    assert(mic->format.nAvgBytesPerSec == 88200);
    SheprdrMediaSession *session = guest.context.session;
    uint64_t grant = sheprdr_media_request(session, SHEPRDR_MICROPHONE, 1);
    assert(sheprdr_media_permission(session, SHEPRDR_MICROPHONE, grant, true));
    RDPAudinSource source = rdp_audin_source(mic);
    assert(source.capture && source.rate == 44100 && source.frames == frames);
    BYTE mono[4096];
    for (size_t i = 0; i < sizeof(mono); ++i) mono[i] = (BYTE)i;
    assert(sheprdr_media_submit(session, SHEPRDR_MICROPHONE, source.capture, mono, 2u * frames, 100));
    assert(rdp_audin_send(mic, 101) == CHANNEL_RC_OK);
    assert(channel->size == 1 + 4u * frames && channel->data[0] == 6);
    for (size_t i = 0; i < frames; ++i) {
        assert(!memcmp(channel->data + 1 + 4 * i, mono + 2 * i, 2));
        assert(!memcmp(channel->data + 3 + 4 * i, mono + 2 * i, 2));
    }
    assert(sheprdr_media_stop(session, SHEPRDR_MICROPHONE, grant));
    assert(!rdp_audin_source(mic).capture);
    assert(rdp_audin_send(mic, 102) == CHANNEL_RC_OK);
    assert(channel->size == 1 + 4u * frames && channel->data[0] == 6);
    for (size_t i = 1; i < channel->size; ++i) assert(!channel->data[i]);
    disconnect_guest(&guest);
}

int main(void) {
    assert(freerdp_register_addin_provider(load_addin, 0) == CHANNEL_RC_OK);
    SheprdrMedia *media = sheprdr_media_create();
    stereo_only(media, "windows", 441);
    stereo_only(media, "xrdp", 2048);
    Guest office = {0}, other = {0};
    connect_guest(&office, media, "office");
    connect_guest(&other, media, "other");
    open_mono(&office);
    open_mono(&other);
    const SheprdrMediaKind mic = SHEPRDR_MICROPHONE;
    SheprdrMediaSession *session = office.context.session;
    assert(!rdp_audin_source(&office.context.mic).capture);
    expect_audio(&office, silence);
    uint64_t grant = sheprdr_media_request(session, mic, 1);
    expect_audio(&office, silence);
    assert(sheprdr_media_permission(session, mic, grant, false));
    expect_audio(&office, silence);
    grant = sheprdr_media_request(session, mic, 1);
    assert(sheprdr_media_permission(session, mic, grant, true));
    RDPAudinSource source = rdp_audin_source(&office.context.mic);
    assert(source.rate == 48000 && source.frames == 4);
    uint64_t capture = source.capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 0));
    expect_audio(&office, silence);
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 90));
    expect_audio(&other, silence);
    expect_audio(&office, samples);
    expect_audio(&office, silence);

    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 95));
    assert(sheprdr_media_stop(session, mic, grant));
    expect_audio(&office, silence);
    grant = sheprdr_media_request(session, mic, 1);
    assert(sheprdr_media_permission(session, mic, grant, true));
    assert(!sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 99));
    capture = rdp_audin_source(&office.context.mic).capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 99));
    expect_audio(&office, samples);

    BYTE change[] = {7, 1,0,0,0};
    assert(peer_send(&office.channel, change, sizeof(change)) == CHANNEL_RC_OK);
    source = rdp_audin_source(&office.context.mic);
    assert(source.rate == 16000 && source.frames == 4 && source.capture != capture);
    assert(!sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 100));
    capture = source.capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, 2, 100));
    expect_audio(&office, silence);
    assert(sheprdr_media_submit(session, mic, capture, samples + 2, sizeof(samples) - 2, 100));
    expect_audio(&office, samples);

    BYTE oversized[] = {3, 0xc1,0x12,0,0, 0,0,0,0}; // 4,801 frames at 48 kHz
    assert(peer_send(&office.channel, oversized, sizeof(oversized)) != CHANNEL_RC_OK);
    assert(sheprdr_media_status(session, mic).state == SHEPRDR_MEDIA_READY);
    assert(rdp_audin_send(&office.context.mic, 100) == CHANNEL_RC_BAD_CHANNEL_HANDLE);
    disconnect_guest(&office);
    session = other.context.session;
    grant = sheprdr_media_request(session, mic, 1);
    assert(sheprdr_media_permission(session, mic, grant, true));
    capture = sheprdr_media_status(session, mic).capture;
    assert(sheprdr_media_submit(session, mic, capture, samples, sizeof(samples), 100));
    SheprdrMediaSession *replacement = sheprdr_media_connect(media, "other", 2);
    assert(replacement && sheprdr_media_status(replacement, mic).state == SHEPRDR_MEDIA_OFF);
    expect_audio(&other, silence);
    BYTE reopen[] = {3, 4,0,0,0, 0,0,0,0};
    assert(peer_send(&other.channel, reopen, sizeof(reopen)) != CHANNEL_RC_OK);
    assert(rdp_audin_send(&other.context.mic, 100) == CHANNEL_RC_BAD_CHANNEL_HANDLE);
    disconnect_guest(&other);
    sheprdr_media_session_destroy(replacement);
    sheprdr_media_destroy(media);
    return 0;
}
