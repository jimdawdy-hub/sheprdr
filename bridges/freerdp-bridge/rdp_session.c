#include "sheprdr_rdp.h"
#include "rdp_audin.h"
#include "rdp_camera.h"
#include "rdp_clipboard.h"

#include <freerdp/addin.h>
#include <freerdp/channels/channels.h>
#include <freerdp/channels/rdpgfx.h>
#include <freerdp/client.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/client/disp.h>
#include <freerdp/client/rdpsnd.h>
#include <freerdp/codec/color.h>
#include <freerdp/error.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/gdi/gfx.h>
#include <freerdp/input.h>
#include <freerdp/scancode.h>
#include <freerdp/settings.h>
#include <openssl/crypto.h>
#include <openssl/pem.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <winpr/cast.h>
#include <winpr/synch.h>
#include <winpr/sysinfo.h>

enum { input_capacity = 512, pin_size = 32, max_certificate_chain = 1 << 20, resize_interval_ms = 500 };

typedef enum { send_key, send_pointer, sync_keys, paste_keys, finish_input } InputKind;

typedef struct {
    InputKind kind;
    uint32_t code;
    uint16_t x, y;
    bool down, repeat;
} InputEvent;

typedef struct {
    DispClientContext *channel;
    uint64_t max_area, send_after_ms, caps_generation;
    uint32_t width, height;
    bool pending;
} DisplayControl;

struct SheprdrRDPSession {
    freerdp *instance;
    SheprdrFrameStore *frames;
    uint64_t generation;
    unsigned char pin[pin_size];
    bool has_pin;
    char first_use_sha256[pin_size * 2 + 1];
    bool certificate_rejected;
    bool certificate_changed;
    bool certificate_outside_validity;
    pthread_t worker;
    bool worker_created;
    bool dynamic_resolution;
    pthread_mutex_t input_lock;
    DisplayControl display; // Protected by input_lock, shared with the channel callbacks.
    RDPPasteboard clipboard;
    SheprdrRDPAudio audio;
    SheprdrMediaSession *microphone, *camera;
    RDPAudin mic;
    RDPCamera *video;
    HANDLE wake, input_finished;
    size_t dequeue_index, input_count;
    InputEvent input[input_capacity];
    atomic_bool stopping;
    atomic_int phase;
    atomic_uint protocol_error;
};

typedef struct {
    rdpContext base;
    SheprdrRDPSession *owner;
    RdpgfxClientContext *gfx;
    bool gfx_initialized;
    bool nla_needs_credentials;
} SessionContext;

static pthread_once_t register_addins_once = PTHREAD_ONCE_INIT;
static bool registered_addins;

typedef struct {
    rdpsndDevicePlugin device;
    UINT32 volume;
} AudioDevice;

static BOOL audio_supported(rdpsndDevicePlugin *device, const AUDIO_FORMAT *format) {
    (void)device;
    return format && format->wFormatTag == WAVE_FORMAT_PCM &&
        format->wBitsPerSample >= 8 && format->wBitsPerSample <= 32 && format->wBitsPerSample % 8 == 0 &&
        (format->nChannels == 1 || format->nChannels == 2) &&
        format->nBlockAlign == format->nChannels * (format->wBitsPerSample / 8) &&
        format->nSamplesPerSec >= 8000 && format->nSamplesPerSec <= 96000;
}

static UINT audio_filter_formats(rdpsndDevicePlugin *device, const AUDIO_FORMAT *formats, size_t count) {
    // FreeRDP 3.33.1 passes its writable server list as const just before applying format:1.
    // Exclude unsupported PCM here because its DSP accepts all PCM without asking the device.
    for (size_t i = 0; i < count; ++i) {
        if (formats[i].wFormatTag == WAVE_FORMAT_PCM && !audio_supported(device, &formats[i]))
            ((AUDIO_FORMAT *)formats)[i].wFormatTag = WAVE_FORMAT_UNKNOWN;
    }
    return CHANNEL_RC_OK;
}

static BOOL audio_open(rdpsndDevicePlugin *device, const AUDIO_FORMAT *format, UINT32 latency) {
    (void)device;
    (void)format;
    (void)latency;
    return TRUE; // No hardware to open. Drop unsupported packets without ending the desktop.
}

static UINT32 audio_volume(rdpsndDevicePlugin *device) { return ((AudioDevice *)device)->volume; }

static BOOL audio_set_volume(rdpsndDevicePlugin *device, UINT32 volume) {
    ((AudioDevice *)device)->volume = volume;
    return TRUE;
}

static UINT audio_play(rdpsndDevicePlugin *device, const AUDIO_FORMAT *format, const BYTE *data, size_t size) {
    if (!audio_supported(device, format) || !data || size % format->nBlockAlign != 0) return 0;
    const SessionContext *context = (const SessionContext *)freerdp_rdpsnd_get_context(device->rdpsnd);
    const SheprdrRDPSession *session = context->owner;
    if (!session->audio.receive || atomic_load(&session->stopping) ||
        atomic_load(&session->phase) != SHEPRDR_RDP_READY) return 0;
    const UINT32 volume = audio_volume(device);
    const int gain[] = {volume & 0xffff, volume >> 16};
    const size_t step = format->wBitsPerSample / 8;
    size_t remaining = size / step;
    while (remaining) {
        int16_t pcm[1024];
        const size_t count = remaining < ARRAYSIZE(pcm) ? remaining : ARRAYSIZE(pcm);
        for (size_t i = 0; i < count; ++i, data += step) {
            // WAVE PCM is unsigned at 8 bits. Wider samples are signed, little-endian.
            const int value = step == 1 ? (data[0] - 128) * 256
                : (int16_t)(data[step - 2] | (data[step - 1] << 8));
            pcm[i] = (int16_t)(value * gain[i % format->nChannels] / UINT16_MAX);
        }
        session->audio.receive(session->audio.context, pcm, count, format->nSamplesPerSec, format->nChannels);
        remaining -= count;
    }
    return 0;
}

static void audio_free(rdpsndDevicePlugin *device) { free(device); }

static UINT VCAPITYPE audio_entry(PFREERDP_RDPSND_DEVICE_ENTRY_POINTS entry) {
    AudioDevice *audio = calloc(1, sizeof(*audio));
    if (!audio) return CHANNEL_RC_NO_MEMORY;
    audio->volume = UINT32_MAX;
    audio->device.ServerFormatAnnounce = audio_filter_formats;
    audio->device.FormatSupported = audio_supported;
    audio->device.Open = audio_open;
    audio->device.GetVolume = audio_volume;
    audio->device.SetVolume = audio_set_volume;
    audio->device.PlayEx = audio_play;
    audio->device.Free = audio_free;
    entry->pRegisterRdpsndDevice(entry->rdpsnd, &audio->device);
    return CHANNEL_RC_OK;
}

static UINT VCAPITYPE microphone_entry(PFREERDP_AUDIN_DEVICE_ENTRY_POINTS entry) {
    const SessionContext *context = (const SessionContext *)entry->rdpcontext;
    if (!context || !context->owner) return CHANNEL_RC_BAD_CHANNEL_HANDLE;
    return rdp_audin_register(entry, &context->owner->mic, context->owner->microphone);
}

static UINT VCAPITYPE camera_entry(IDRDYNVC_ENTRY_POINTS *entries) {
    const SessionContext *context = (const SessionContext *)entries->GetRdpContext(entries);
    if (!context || !context->owner) return CHANNEL_RC_BAD_CHANNEL_HANDLE;
    SheprdrRDPSession *session = context->owner;
    return rdp_camera_register(entries, &session->video, session->camera, session->wake);
}

static PVIRTUALCHANNELENTRY load_addin(LPCSTR name, LPCSTR subsystem, LPCSTR type, DWORD flags) {
    if (!strcmp(name, RDPECAM_CHANNEL_NAME)) {
        if (subsystem)
            return !strcmp(subsystem, "sheprdr") ? WINPR_FUNC_PTR_CAST(&rdp_camera_entry, PVIRTUALCHANNELENTRY) : NULL;
        return (flags & FREERDP_ADDIN_CHANNEL_DYNAMIC) ? WINPR_FUNC_PTR_CAST(&camera_entry, PVIRTUALCHANNELENTRY) : NULL;
    }
    if (subsystem && !strcmp(name, AUDIN_CHANNEL_NAME))
        return !strcmp(subsystem, "sheprdr") ? WINPR_FUNC_PTR_CAST(&microphone_entry, PVIRTUALCHANNELENTRY) : NULL;
    if (subsystem && !strcmp(name, RDPSND_CHANNEL_NAME) && !strcmp(subsystem, "sheprdr"))
        return WINPR_FUNC_PTR_CAST(&audio_entry, PVIRTUALCHANNELENTRY);
    return freerdp_channels_load_static_addin_entry(name, subsystem, type, flags);
}

static void register_addins(void) {
    registered_addins = freerdp_register_addin_provider(load_addin, 0) == CHANNEL_RC_OK;
}

static int hex_value(unsigned char character) {
    if (character >= '0' && character <= '9') return character - '0';
    if (character >= 'a' && character <= 'f') return character - 'a' + 10;
    if (character >= 'A' && character <= 'F') return character - 'A' + 10;
    return -1;
}

static bool parse_pin(const char *hex, unsigned char *pin) {
    if (strlen(hex) != pin_size * 2) return false;
    for (size_t i = 0; i < pin_size; i++) {
        const int high = hex_value((unsigned char)hex[i * 2]);
        const int low = hex_value((unsigned char)hex[i * 2 + 1]);
        if (high < 0 || low < 0) return false;
        pin[i] = (unsigned char)((high << 4) | low);
    }
    return true;
}

static int verify_certificate(freerdp *instance, const BYTE *data, size_t length,
                              const char *host, UINT16 port, DWORD flags) {
    const SessionContext *context = (const SessionContext *)instance->context;
    SheprdrRDPSession *session = context->owner;
    const rdpSettings *settings = context->base.settings;
    session->certificate_rejected = true;
    if ((flags & (VERIFY_CERT_FLAG_GATEWAY | VERIFY_CERT_FLAG_REDIRECT)) != 0 ||
        length == 0 || length > max_certificate_chain ||
        host == NULL || strcasecmp(host, freerdp_settings_get_string(settings, FreeRDP_ServerHostname)) != 0 ||
        port != freerdp_settings_get_uint32(settings, FreeRDP_ServerPort)) {
        return 0;
    }
    BIO *chain = BIO_new_mem_buf(data, (int)length);
    if (chain == NULL) return 0;
    X509 *leaf = PEM_read_bio_X509(chain, NULL, NULL, NULL);
    BIO_free(chain);
    if (leaf == NULL) return 0;
    unsigned char digest[EVP_MAX_MD_SIZE];
    unsigned int digest_length = 0;
    const bool hashed = X509_digest(leaf, EVP_sha256(), digest, &digest_length) == 1 &&
        digest_length == pin_size;
    const bool current = X509_cmp_current_time(X509_get0_notBefore(leaf)) < 0 &&
        X509_cmp_current_time(X509_get0_notAfter(leaf)) > 0;
    X509_free(leaf);
    if (!hashed) return 0;
    if (!current) {
        session->certificate_outside_validity = true;
        return 0;
    }
    if (session->has_pin && CRYPTO_memcmp(digest, session->pin, pin_size) == 0) {
        session->certificate_rejected = false;
        return 2;
    }
    if (session->has_pin || (flags & VERIFY_CERT_FLAG_CHANGED) != 0) {
        session->certificate_changed = true;
        return 0;
    }
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < pin_size; i++) {
        session->first_use_sha256[i * 2] = hex[digest[i] >> 4];
        session->first_use_sha256[i * 2 + 1] = hex[digest[i] & 15];
    }
    // End this handshake before authentication. Approval starts a fresh pinned connection.
    return 0;
}

static BOOL authenticate(freerdp *instance, char **username, char **password,
                         char **domain, rdp_auth_reason reason) {
    // FreeRDP reports a declined credential prompt as cancellation. Mark the
    // NLA case so a profile without credentials can show the sign-in action.
    if (reason == AUTH_NLA) ((SessionContext *)instance->context)->nla_needs_credentials = true;
    (void)username;
    (void)password;
    (void)domain;
    // A TLS-only xrdp session can show its own login screen. FreeRDP must
    // never fall back to a prompt on the app's standard input.
    return reason == AUTH_TLS;
}

static BOOL begin_paint(rdpContext *context) {
    HGDI_WND window = context->gdi->primary->hdc->hwnd;
    if (window != NULL) {
        window->invalid->null = TRUE;
        window->ninvalid = 0;
    }
    return TRUE;
}

static BOOL end_paint(rdpContext *context) {
    rdpGdi *gdi = context->gdi;
    const HGDI_WND window = gdi->primary->hdc->hwnd;
    if (window == NULL || window->invalid->null) return TRUE;
    const GDI_RGN damage = *window->invalid;
    if (damage.x < 0 || damage.y < 0 || damage.w <= 0 || damage.h <= 0) return FALSE;
    const SheprdrRect rect = {
        (size_t)damage.x, (size_t)damage.y, (size_t)damage.w, (size_t)damage.h
    };
    SheprdrRDPSession *owner = ((SessionContext *)context)->owner;
    return sheprdr_frame_store_update(owner->frames, owner->generation, gdi->primary_buffer,
                                       (size_t)gdi->height * gdi->stride, gdi->stride, &rect, 1);
}

static bool valid_desktop_size(UINT32 width, UINT32 height) {
    return width > 0 && width <= 8192 && height > 0 && height <= 8192;
}

static BOOL desktop_resize(rdpContext *context) {
    SheprdrRDPSession *owner = ((SessionContext *)context)->owner;
    // gdi_resize finishes any open paint against the old buffer. Keep the
    // recursive update lock through the frame-store swap so paints cannot race it.
    rdp_update_lock(context->update);
    const UINT32 width = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopWidth);
    const UINT32 height = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopHeight);
    const bool resized = valid_desktop_size(width, height) && gdi_resize(context->gdi, width, height) &&
        sheprdr_frame_store_resize(owner->frames, owner->generation, width, height);
    rdp_update_unlock(context->update);
    return resized;
}

static bool initialize_graphics_pipeline(SessionContext *context) {
    if (context->base.gdi == NULL || context->gfx == NULL || context->gfx_initialized) return true;
    context->gfx_initialized = gdi_graphics_pipeline_init(context->base.gdi, context->gfx);
    return context->gfx_initialized;
}

static UINT display_caps(DispClientContext *channel, UINT32 monitors, UINT32 factor_a, UINT32 factor_b) {
    SheprdrRDPSession *session = channel->custom;
    pthread_mutex_lock(&session->input_lock);
    DisplayControl *display = &session->display;
    if (display->channel == channel) {
        display->caps_generation++;
        const uint64_t area = (uint64_t)factor_a * factor_b;
        const uint64_t limit = DISPLAY_CONTROL_MAX_MONITOR_WIDTH * DISPLAY_CONTROL_MAX_MONITOR_HEIGHT;
        display->max_area = monitors * (area < limit ? area : limit);
        // A login handoff can open a new server channel without changing the window size.
        display->pending = display->width != 0;
        // Like FreeRDP's X11 client, wait out the interval when Windows ignores early layouts.
        const uint64_t earliest = GetTickCount64() + resize_interval_ms;
        if (display->send_after_ms < earliest) display->send_after_ms = earliest;
        SetEvent(session->wake);
    }
    pthread_mutex_unlock(&session->input_lock);
    return CHANNEL_RC_OK;
}

static void channel_connected(void *value, const ChannelConnectedEventArgs *event) {
    SessionContext *context = value;
    if (strcmp(event->name, DISP_DVC_CHANNEL_NAME) == 0 && event->pInterface &&
        context->owner->dynamic_resolution) {
        DispClientContext *channel = event->pInterface;
        pthread_mutex_lock(&context->owner->input_lock);
        context->owner->display.channel = channel;
        context->owner->display.max_area = 0;
        channel->custom = context->owner;
        channel->DisplayControlCaps = display_caps;
        pthread_mutex_unlock(&context->owner->input_lock);
    }
    if (strcmp(event->name, CLIPRDR_SVC_CHANNEL_NAME) == 0 && event->pInterface)
        rdp_clipboard_attach(&context->owner->clipboard, event->pInterface);
    if (strcmp(event->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
        context->gfx = event->pInterface;
        if (!initialize_graphics_pipeline(context)) {
            freerdp_abort_connect_context(&context->base);
        }
    }
}

static void channel_disconnected(void *value, const ChannelDisconnectedEventArgs *event) {
    SessionContext *context = value;
    if (strcmp(event->name, DISP_DVC_CHANNEL_NAME) == 0) {
        pthread_mutex_lock(&context->owner->input_lock);
        if (context->owner->display.channel == event->pInterface) {
            context->owner->display.channel = NULL;
            context->owner->display.max_area = 0;
        }
        pthread_mutex_unlock(&context->owner->input_lock);
    }
    if (strcmp(event->name, CLIPRDR_SVC_CHANNEL_NAME) == 0)
        rdp_clipboard_detach(&context->owner->clipboard);
    if (strcmp(event->name, RDPGFX_DVC_CHANNEL_NAME) == 0 && event->pInterface == context->gfx) {
        if (context->gfx_initialized) {
            gdi_graphics_pipeline_uninit(context->base.gdi, context->gfx);
        }
        context->gfx_initialized = false;
        context->gfx = NULL;
    }
}

static BOOL pre_connect(freerdp *instance) {
    SessionContext *context = (SessionContext *)instance->context;
    return !atomic_load(&context->owner->stopping) &&
        PubSub_SubscribeChannelConnected(context->base.pubSub, channel_connected) >= 0 &&
        PubSub_SubscribeChannelDisconnected(context->base.pubSub, channel_disconnected) >= 0;
}

static BOOL post_connect(freerdp *instance) {
    SessionContext *context = (SessionContext *)instance->context;
    SheprdrRDPSession *owner = context->owner;
    const rdpSettings *settings = context->base.settings;
    const UINT32 width = freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth);
    const UINT32 height = freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight);
    if (!valid_desktop_size(width, height) || !gdi_init(instance, PIXEL_FORMAT_BGRX32)) return FALSE;
    if (!sheprdr_frame_store_begin(owner->frames, owner->generation, width, height) ||
        !initialize_graphics_pipeline(context)) {
        return FALSE;
    }
    context->base.update->BeginPaint = begin_paint;
    context->base.update->EndPaint = end_paint;
    context->base.update->DesktopResize = desktop_resize;
    return TRUE;
}

static void post_disconnect(freerdp *instance) {
    SessionContext *context = (SessionContext *)instance->context;
    rdp_clipboard_detach(&context->owner->clipboard);
    PubSub_UnsubscribeChannelConnected(context->base.pubSub, channel_connected);
    PubSub_UnsubscribeChannelDisconnected(context->base.pubSub, channel_disconnected);
    if (context->gfx_initialized) {
        gdi_graphics_pipeline_uninit(context->base.gdi, context->gfx);
    }
    context->gfx_initialized = false;
    context->gfx = NULL;
    gdi_free(instance);
}

static bool configure_account(rdpSettings *settings, const char *account) {
    if (!account) return true;
    char *user = NULL, *domain = NULL;
    if (!freerdp_parse_username(account, &user, &domain)) return false;
    const bool ok = freerdp_settings_set_string(settings, FreeRDP_Username, user) &&
                    freerdp_settings_set_string(settings, FreeRDP_Domain, domain ? domain : "");
    free(user);
    free(domain);
    return ok;
}

static bool configure(freerdp *instance, const SheprdrRDPOptions *options) {
    rdpSettings *settings = instance->context->settings;
    const char *const audio[] = {RDPSND_CHANNEL_NAME, "sys:sheprdr", "format:1"};
    const char *const input[] = {AUDIN_CHANNEL_NAME, "sys:sheprdr", "format:1"};
    const char *const video[] = {RDPECAM_CHANNEL_NAME, "sys:sheprdr"};
    if (options->microphone && options->camera && options->microphone != options->camera) return false;
    return freerdp_settings_set_string(settings, FreeRDP_ServerHostname, options->host) &&
        freerdp_settings_set_uint32(settings, FreeRDP_ServerPort, options->port) &&
        freerdp_settings_set_uint32(settings, FreeRDP_DesktopWidth, options->width) &&
        freerdp_settings_set_uint32(settings, FreeRDP_DesktopHeight, options->height) &&
        freerdp_settings_set_uint32(settings, FreeRDP_ColorDepth, 32) &&
        freerdp_settings_set_uint32(settings, FreeRDP_TcpConnectTimeout, 5000) &&
        freerdp_settings_set_bool(settings, FreeRDP_RdpSecurity, FALSE) &&
        freerdp_settings_set_bool(settings, FreeRDP_TlsSecurity, TRUE) &&
        freerdp_settings_set_bool(settings, FreeRDP_NlaSecurity, TRUE) &&
        // Match DiscoveryRDPProbe. KRdp 6.7.4 can select HYBRID_EX even when it cannot accept NLA.
        freerdp_settings_set_bool(settings, FreeRDP_ExtSecurity, FALSE) &&
        freerdp_settings_set_bool(settings, FreeRDP_IgnoreCertificate, FALSE) &&
        // Password logins need an explicit fingerprint even for a CA-issued certificate.
        freerdp_settings_set_bool(settings, FreeRDP_ExternalCertificateManagement,
                                  options->certificate_sha256 != NULL || options->password != NULL) &&
        freerdp_settings_set_bool(settings, FreeRDP_AudioCapture, options->microphone != NULL) &&
        // Both input channels borrow callbacks until Close. Serialize sends with Close.
        ((!options->microphone && !options->camera) ||
         freerdp_settings_set_bool(settings, FreeRDP_SynchronousDynamicChannels, TRUE)) &&
        (!options->microphone || freerdp_client_add_dynamic_channel(settings, ARRAYSIZE(input), input)) &&
        (!options->camera || freerdp_client_add_dynamic_channel(settings, ARRAYSIZE(video), video)) &&
        freerdp_settings_set_bool(settings, FreeRDP_RemoteConsoleAudio, FALSE) &&
        freerdp_settings_set_bool(settings, FreeRDP_AudioPlayback, options->audio.receive != NULL) &&
        (!options->audio.receive ||
         (freerdp_client_add_static_channel(settings, ARRAYSIZE(audio), audio) &&
          freerdp_client_add_dynamic_channel(settings, ARRAYSIZE(audio), audio))) &&
        freerdp_settings_set_bool(settings, FreeRDP_RedirectClipboard, TRUE) &&
        freerdp_settings_set_uint32(settings, FreeRDP_ClipboardFeatureMask,
                                    CLIPRDR_FLAG_LOCAL_TO_REMOTE | CLIPRDR_FLAG_REMOTE_TO_LOCAL) &&
        freerdp_settings_set_bool(settings, FreeRDP_DynamicResolutionUpdate, options->dynamic_resolution) &&
        freerdp_settings_set_bool(settings, FreeRDP_SupportDisplayControl, options->dynamic_resolution) &&
        freerdp_settings_set_bool(settings, FreeRDP_SupportErrorInfoPdu, TRUE) &&
        freerdp_settings_set_bool(settings, FreeRDP_SupportGraphicsPipeline, TRUE) &&
        freerdp_settings_set_bool(settings, FreeRDP_GfxH264, TRUE) &&
        // FreeRDP omits all RDPGFX 10.x capabilities when limited to AVC420.
        freerdp_settings_set_bool(settings, FreeRDP_GfxAVC444, TRUE) &&
        freerdp_settings_set_bool(settings, FreeRDP_GfxAVC444v2, TRUE) &&
        freerdp_settings_set_bool(settings, FreeRDP_AutoReconnectionEnabled, FALSE) &&
        configure_account(settings, options->username) &&
        (options->password == NULL || freerdp_settings_set_string(settings, FreeRDP_Password, options->password));
}

static bool configure_tile(freerdp *instance, const SheprdrRDPOptions *options) {
    return configure(instance, options) &&
        freerdp_settings_set_bool(instance->context->settings, FreeRDP_ExternalCertificateManagement, TRUE) &&
        freerdp_settings_set_bool(instance->context->settings, FreeRDP_RedirectClipboard, FALSE);
}

static bool take_input(SheprdrRDPSession *session, InputEvent *event) {
    pthread_mutex_lock(&session->input_lock);
    const bool pending = session->input_count != 0 && !atomic_load(&session->stopping);
    if (pending) {
        *event = session->input[session->dequeue_index];
        session->dequeue_index = (session->dequeue_index + 1) % input_capacity;
        session->input_count--;
    }
    if (session->input_count == 0) ResetEvent(session->wake);
    pthread_mutex_unlock(&session->input_lock);
    return pending;
}

static bool transmit(rdpInput *input, InputEvent event) {
    switch (event.kind) {
        case finish_input:
            return SetEvent(((SessionContext *)input->context)->owner->input_finished);
        case send_key:
            return freerdp_input_send_keyboard_event_ex(input, event.down, event.repeat, event.code);
        case send_pointer:
            return freerdp_input_send_mouse_event(input, (UINT16)event.code, event.x, event.y);
        case sync_keys:
            return freerdp_input_send_synchronize_event(input, event.code);
        case paste_keys: {
            const bool shift = event.code != 0;
            return freerdp_input_send_keyboard_event_ex(input, TRUE, FALSE, RDP_SCANCODE_LCONTROL) &&
                (!shift || freerdp_input_send_keyboard_event_ex(input, TRUE, FALSE, RDP_SCANCODE_LSHIFT)) &&
                freerdp_input_send_keyboard_event_ex(input, TRUE, FALSE, RDP_SCANCODE_KEY_V) &&
                freerdp_input_send_keyboard_event_ex(input, FALSE, FALSE, RDP_SCANCODE_KEY_V) &&
                (!shift || freerdp_input_send_keyboard_event_ex(input, FALSE, FALSE, RDP_SCANCODE_LSHIFT)) &&
                freerdp_input_send_keyboard_event_ex(input, FALSE, FALSE, RDP_SCANCODE_LCONTROL);
        }
    }
    return false;
}

static bool valid_layout(uint32_t width, uint32_t height) {
    return width >= DISPLAY_CONTROL_MIN_MONITOR_WIDTH && width <= DISPLAY_CONTROL_MAX_MONITOR_WIDTH &&
        height >= DISPLAY_CONTROL_MIN_MONITOR_HEIGHT && height <= DISPLAY_CONTROL_MAX_MONITOR_HEIGHT;
}

// Called only by the transport worker. No polling while waiting for server support.
static DWORD service_resize(SheprdrRDPSession *session, UINT64 now) {
    pthread_mutex_lock(&session->input_lock);
    DisplayControl *display = &session->display;
    DispClientContext *channel = display->channel;
    if (!display->pending || !channel || !display->max_area) {
        pthread_mutex_unlock(&session->input_lock);
        return INFINITE;
    }
    if (now < display->send_after_ms) {
        const DWORD delay = (DWORD)(display->send_after_ms - now);
        pthread_mutex_unlock(&session->input_lock);
        return delay;
    }
    const uint32_t width = display->width;
    const uint32_t height = display->height;
    if (!valid_layout(width, height) || (uint64_t)width * height > display->max_area ||
        !channel->SendMonitorLayout || atomic_load(&session->stopping)) {
        display->pending = false;
        pthread_mutex_unlock(&session->input_lock);
        return INFINITE;
    }
    const uint64_t caps_generation = display->caps_generation;
    display->send_after_ms = now + resize_interval_ms;
    pthread_mutex_unlock(&session->input_lock);

    DISPLAY_CONTROL_MONITOR_LAYOUT layout = {
        .Flags = DISPLAY_CONTROL_MONITOR_PRIMARY, .Width = width, .Height = height,
        // Physical dimensions in millimeters at 96 DPI.
        .PhysicalWidth = (width * 254 + 480) / 960, .PhysicalHeight = (height * 254 + 480) / 960,
        .DesktopScaleFactor = 100, .DeviceScaleFactor = 100,
    };
    // The plugin lives until transport teardown. Its lock serializes sends with
    // channel closure, which may invoke our disconnect callback synchronously.
    const UINT result = channel->SendMonitorLayout(channel, 1, &layout);
    pthread_mutex_lock(&session->input_lock);
    // The same plugin context can already have new caps by the time this returns.
    if (display->channel == channel && display->caps_generation == caps_generation) {
        if (result == CHANNEL_RC_NOT_OPEN) {
            display->max_area = 0; // Wait for fresh caps, even if the window changes again.
        } else if (display->width == width && display->height == height) {
            display->pending = false;
        }
    }
    pthread_mutex_unlock(&session->input_lock);
    return INFINITE;
}

static void run_connection(SheprdrRDPSession *session) {
    rdpContext *context = session->instance->context;
    while (!atomic_load(&session->stopping) && !freerdp_shall_disconnect_context(context)) {
        HANDLE handles[MAXIMUM_WAIT_OBJECTS] = { session->wake };
        const DWORD count = freerdp_get_event_handles(context, handles + 1, MAXIMUM_WAIT_OBJECTS - 1);
        if (count == 0) break;
        DWORD delay = service_resize(session, GetTickCount64());
        const DWORD audio_delay = rdp_audin_service(&session->mic, GetTickCount64());
        if (audio_delay < delay) delay = audio_delay;
        const DWORD video_delay = rdp_camera_service(session->video, GetTickCount64());
        if (video_delay < delay) delay = video_delay;
        const DWORD event_result = WaitForMultipleObjects(count + 1, handles, FALSE, delay);
        if (event_result == WAIT_TIMEOUT) continue;
        if (event_result == WAIT_FAILED || atomic_load(&session->stopping) ||
            !freerdp_check_event_handles(context)) break;
        InputEvent event;
        while (take_input(session, &event)) {
            if (!transmit(context->input, event)) return;
        }
    }
}

static void *transport_worker(void *value) {
    SheprdrRDPSession *session = value;
    const bool connected = !atomic_load(&session->stopping) && freerdp_connect(session->instance);
    if (connected) {
        atomic_store(&session->phase, SHEPRDR_RDP_READY);
        run_connection(session);
    }
    const SessionContext *context = (const SessionContext *)session->instance->context;
    sheprdr_media_disconnect(session->microphone ? session->microphone : session->camera);
    atomic_store(&session->protocol_error, !connected && context->nla_needs_credentials
        ? FREERDP_ERROR_CONNECT_NO_OR_MISSING_CREDENTIALS
        : freerdp_get_last_error(session->instance->context));
    sheprdr_frame_store_end(session->frames, session->generation);
    atomic_store(&session->phase, atomic_load(&session->stopping) ? SHEPRDR_RDP_STOPPED : SHEPRDR_RDP_FAILED);
    if (connected) freerdp_disconnect(session->instance);
    if (session->audio.receive) session->audio.receive(session->audio.context, NULL, 0, 0, 0);
    return NULL;
}

static SheprdrRDPSession *start_session(const SheprdrRDPOptions *options,
                                        bool (*setup)(freerdp *, const SheprdrRDPOptions *)) {
    if (options == NULL || options->host == NULL || options->host[0] == '\0' ||
        options->port == 0 || options->generation == 0 ||
        !valid_desktop_size(options->width, options->height) ||
        pthread_once(&register_addins_once, register_addins) != 0 || !registered_addins) {
        return NULL;
    }
    SheprdrRDPSession *session = calloc(1, sizeof(*session));
    if (session == NULL) return NULL;
    atomic_init(&session->stopping, false);
    session->clipboard.stopping = &session->stopping;
    atomic_init(&session->phase, SHEPRDR_RDP_CONNECTING);
    atomic_init(&session->protocol_error, 0);
    session->generation = options->generation;
    session->dynamic_resolution = options->dynamic_resolution;
    session->audio = options->audio;
    session->microphone = options->microphone;
    session->camera = options->camera;
    session->has_pin = options->certificate_sha256 != NULL;
    if ((session->has_pin && !parse_pin(options->certificate_sha256, session->pin)) ||
        pthread_mutex_init(&session->input_lock, NULL) != 0) {
        free(session);
        return NULL;
    }
    if (pthread_mutex_init(&session->clipboard.lock, NULL) != 0) {
        pthread_mutex_destroy(&session->input_lock);
        free(session);
        return NULL;
    }
    session->frames = sheprdr_frame_store_create();
    session->wake = CreateEvent(NULL, TRUE, FALSE, NULL);
    session->instance = freerdp_new();
    if (session->frames == NULL || session->wake == NULL || session->instance == NULL) {
        sheprdr_rdp_destroy(session);
        return NULL;
    }
    freerdp *instance = session->instance;
    instance->ContextSize = sizeof(SessionContext);
    instance->PreConnect = pre_connect;
    instance->PostConnect = post_connect;
    instance->PostDisconnect = post_disconnect;
    instance->LoadChannels = freerdp_client_load_channels;
    instance->VerifyX509Certificate = verify_certificate;
    instance->AuthenticateEx = authenticate;
    if (!freerdp_context_new(instance) || !setup(instance, options)) {
        sheprdr_rdp_destroy(session);
        return NULL;
    }
    ((SessionContext *)instance->context)->owner = session;
    if (pthread_create(&session->worker, NULL, transport_worker, session) != 0) {
        sheprdr_rdp_destroy(session);
        return NULL;
    }
    session->worker_created = true;
    return session;
}

SheprdrRDPSession *sheprdr_rdp_start(const SheprdrRDPOptions *options) {
    return start_session(options, configure);
}

SheprdrRDPSession *sheprdr_rdp_start_tile(const SheprdrRDPOptions *options) {
    return start_session(options, configure_tile);
}

uint64_t sheprdr_rdp_clock_ms(void) { return GetTickCount64(); }

bool sheprdr_rdp_submit_microphone(SheprdrRDPSession *session, uint64_t capture,
                                   const int16_t *samples, size_t count, uint64_t recorded_ms) {
    if (!session || count > SHEPRDR_MEDIA_MAX_AUDIO_BYTES / sizeof(*samples) ||
        atomic_load(&session->phase) != SHEPRDR_RDP_READY || atomic_load(&session->stopping) ||
        !sheprdr_media_submit(session->microphone, SHEPRDR_MICROPHONE, capture, samples,
                              count * sizeof(*samples), recorded_ms)) return false;
    return SetEvent(session->wake);
}

void sheprdr_rdp_begin_stop(SheprdrRDPSession *session) {
    if (!session) return;
    atomic_store(&session->stopping, true);
    sheprdr_media_disconnect(session->microphone ? session->microphone : session->camera);
    SetEvent(session->wake);
}

void sheprdr_rdp_stop(SheprdrRDPSession *session) {
    if (!session->worker_created) return;
    sheprdr_rdp_begin_stop(session);
    freerdp_abort_connect_context(session->instance->context);
    pthread_join(session->worker, NULL);
    session->worker_created = false;
}

void sheprdr_rdp_destroy(SheprdrRDPSession *session) {
    if (session == NULL) return;
    sheprdr_rdp_stop(session);
    if (session->instance != NULL) {
        freerdp_context_free(session->instance);
        freerdp_free(session->instance);
    }
    if (session->wake != NULL) CloseHandle(session->wake);
    if (session->input_finished != NULL) CloseHandle(session->input_finished);
    sheprdr_frame_store_destroy(session->frames);
    pthread_mutex_destroy(&session->input_lock);
    rdp_clipboard_detach(&session->clipboard);
    pthread_mutex_destroy(&session->clipboard.lock);
    free(session);
}

static bool clipboard_live(SheprdrRDPSession *session) {
    return atomic_load(&session->phase) == SHEPRDR_RDP_READY && !atomic_load(&session->stopping);
}

bool sheprdr_rdp_clipboard_connected(SheprdrRDPSession *session) {
    if (!clipboard_live(session)) return false;
    pthread_mutex_lock(&session->clipboard.lock);
    const bool ready = session->clipboard.ready;
    pthread_mutex_unlock(&session->clipboard.lock);
    return ready;
}

bool sheprdr_rdp_clipboard_ready(SheprdrRDPSession *session) {
    if (!clipboard_live(session)) return false;
    pthread_mutex_lock(&session->clipboard.lock);
    const bool ready = session->clipboard.ready && !session->clipboard.awaiting_ack;
    pthread_mutex_unlock(&session->clipboard.lock);
    return ready;
}

void sheprdr_rdp_set_clipboard_active(SheprdrRDPSession *session, bool active) {
    rdp_clipboard_set_active(&session->clipboard, active && clipboard_live(session));
}

SheprdrRDPClipboardData sheprdr_rdp_take_clipboard(SheprdrRDPSession *session) {
    SheprdrRDPClipboardData value = {0};
    if (clipboard_live(session))
        value.data = rdp_clipboard_take(&session->clipboard, &value.format, &value.size);
    return value;
}

bool sheprdr_rdp_sync_text(SheprdrRDPSession *session, const uint8_t *utf16le, size_t size) {
    return clipboard_live(session) && rdp_clipboard_sync_text(&session->clipboard, utf16le, size);
}

bool sheprdr_rdp_offer_text(SheprdrRDPSession *session, const uint8_t *utf16le, size_t size) {
    return clipboard_live(session) && rdp_clipboard_offer(&session->clipboard, utf16le, size);
}

bool sheprdr_rdp_offer_image(SheprdrRDPSession *session, const uint8_t *png, size_t png_size,
                             const uint8_t *dib, size_t dib_size, bool explicit_offer) {
    return clipboard_live(session) &&
           rdp_clipboard_offer_image(&session->clipboard, png, png_size, dib, dib_size, explicit_offer);
}

SheprdrPasteResult sheprdr_rdp_paste_result(SheprdrRDPSession *session) {
    return clipboard_live(session) ? rdp_clipboard_result(&session->clipboard) : SHEPRDR_PASTE_FAILED;
}

void sheprdr_rdp_cancel_paste(SheprdrRDPSession *session) {
    if (!atomic_load(&session->stopping)) rdp_clipboard_cancel(&session->clipboard);
}

bool sheprdr_rdp_paste_data_sent(SheprdrRDPSession *session) {
    if (atomic_load(&session->stopping)) return false;
    pthread_mutex_lock(&session->clipboard.lock);
    const bool sent = session->clipboard.data_sent;
    pthread_mutex_unlock(&session->clipboard.lock);
    return sent;
}

SheprdrRDPStatus sheprdr_rdp_status(const SheprdrRDPSession *session) {
    const SheprdrRDPPhase phase = (SheprdrRDPPhase)atomic_load(&session->phase);
    // The transport may report its own teardown error after our certificate veto.
    // Never let that turn a rejected handshake into a retryable network failure.
    const bool rejected = phase == SHEPRDR_RDP_FAILED && session->certificate_rejected;
    return (SheprdrRDPStatus){
        .phase = phase,
        .protocol_error = rejected ? FREERDP_ERROR_TLS_CONNECT_FAILED : atomic_load(&session->protocol_error),
    };
}

SheprdrRDPError sheprdr_rdp_error(uint32_t protocol_error) {
    // FreeRDP uses a mutable process-wide RPC buffer outside its three native error classes.
    if (GET_FREERDP_ERROR_CLASS(protocol_error) > FREERDP_ERROR_CONNECT_CLASS)
        return (SheprdrRDPError){0};
    return (SheprdrRDPError){
        .message = freerdp_get_last_error_string(protocol_error),
        .category = freerdp_get_last_error_category(protocol_error),
    };
}

SheprdrRDPCertificateFailure sheprdr_rdp_certificate_failure(const SheprdrRDPSession *session) {
    const SheprdrRDPStatus status = sheprdr_rdp_status(session);
    if (status.phase != SHEPRDR_RDP_FAILED || status.protocol_error != FREERDP_ERROR_TLS_CONNECT_FAILED)
        return (SheprdrRDPCertificateFailure){0};
    return (SheprdrRDPCertificateFailure){
        .first_use_sha256 = session->first_use_sha256[0] != '\0' ? session->first_use_sha256 : NULL,
        .certificate_changed = session->certificate_changed,
        .certificate_outside_validity = session->certificate_outside_validity,
    };
}

bool sheprdr_rdp_request_resize(SheprdrRDPSession *session, uint64_t generation,
                                uint32_t width, uint32_t height) {
    if (generation != session->generation || !session->dynamic_resolution ||
        !valid_layout(width, height)) return false;
    pthread_mutex_lock(&session->input_lock);
    const int phase = atomic_load(&session->phase);
    const bool accepted = !atomic_load(&session->stopping) &&
        (phase == SHEPRDR_RDP_CONNECTING || phase == SHEPRDR_RDP_READY);
    if (accepted) {
        session->display.width = width & ~1u; // MS-RDPEDISP requires even widths.
        session->display.height = height;
        session->display.pending = true;
        SetEvent(session->wake);
    }
    pthread_mutex_unlock(&session->input_lock);
    return accepted;
}

SheprdrFrameActivity sheprdr_rdp_frame_activity(SheprdrRDPSession *session) {
    if (atomic_load(&session->phase) != SHEPRDR_RDP_READY) return (SheprdrFrameActivity){0};
    return sheprdr_frame_store_activity(session->frames, session->generation);
}

SheprdrFrame *sheprdr_rdp_snapshot(SheprdrRDPSession *session, uint64_t after_revision) {
    if (atomic_load(&session->phase) != SHEPRDR_RDP_READY) return NULL;
    return sheprdr_frame_store_snapshot(session->frames, after_revision);
}

static bool enqueue(SheprdrRDPSession *session, InputEvent event) {
    pthread_mutex_lock(&session->input_lock);
    const bool ready = atomic_load(&session->phase) == SHEPRDR_RDP_READY &&
        !atomic_load(&session->stopping);
    const bool accepted = ready && session->input_count < input_capacity;
    if (accepted) {
        const size_t index = (session->dequeue_index + session->input_count) % input_capacity;
        session->input[index] = event;
        session->input_count++;
        SetEvent(session->wake);
    } else if (ready) {
        // A dropped key or button release could leave the guest held down.
        // Abort this connection if the complete input sequence will not fit.
        freerdp_abort_connect_context(session->instance->context);
    }
    pthread_mutex_unlock(&session->input_lock);
    return accepted;
}

bool sheprdr_rdp_finish_input(SheprdrRDPSession *session) {
    if (session->input_finished) return false;
    session->input_finished = CreateEvent(NULL, TRUE, FALSE, NULL);
    return session->input_finished && enqueue(session, (InputEvent){.kind = finish_input}) &&
        WaitForSingleObject(session->input_finished, 250) == WAIT_OBJECT_0;
}

bool sheprdr_rdp_key(SheprdrRDPSession *session, uint32_t scan_code, bool down, bool repeat) {
    return enqueue(session, (InputEvent){.kind = send_key, .code = scan_code, .down = down, .repeat = repeat});
}

bool sheprdr_rdp_paste_keys(SheprdrRDPSession *session, bool shift) {
    if (!clipboard_live(session)) return false;
    pthread_mutex_lock(&session->clipboard.lock);
    const bool accepted = session->clipboard.result == SHEPRDR_PASTE_ACCEPTED &&
        enqueue(session, (InputEvent){.kind = paste_keys, .code = shift});
    pthread_mutex_unlock(&session->clipboard.lock);
    return accepted;
}

bool sheprdr_rdp_pointer(SheprdrRDPSession *session, uint16_t flags, uint16_t x, uint16_t y) {
    return enqueue(session, (InputEvent){.kind = send_pointer, .code = flags, .x = x, .y = y});
}

bool sheprdr_rdp_sync_keys(SheprdrRDPSession *session, uint32_t toggles) {
    return enqueue(session, (InputEvent){.kind = sync_keys, .code = toggles});
}
