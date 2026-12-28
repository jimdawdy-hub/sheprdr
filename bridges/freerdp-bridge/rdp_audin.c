#include "rdp_audin.h"
#include <string.h>

static BOOL supported(IAudinDevice *device, const AUDIO_FORMAT *format) {
    (void)device;
    return format && format->wFormatTag == WAVE_FORMAT_PCM && format->wBitsPerSample == 16 &&
           format->nChannels == 1 && format->nBlockAlign == 2 &&
           format->nSamplesPerSec >= 8000 && format->nSamplesPerSec <= 48000;
}

static UINT set_format(IAudinDevice *device, const AUDIO_FORMAT *format, UINT32 frames) {
    RDPAudin *mic = (RDPAudin *)device;
    if (mic->open) return ERROR_INVALID_DATA;
    if (!supported(device, format) || !frames || frames > format->nSamplesPerSec / 10) {
        sheprdr_media_microphone_failed(mic->session);
        return ERROR_INVALID_DATA;
    }
    mic->format = *format;
    // FreeRDP's stereo fallback changes the channel count but keeps the wire byte rate.
    mic->format.nAvgBytesPerSec = format->nSamplesPerSec * format->nBlockAlign;
    mic->format.cbSize = 0;
    mic->format.data = NULL;
    mic->frames = frames;
    return CHANNEL_RC_OK;
}

static UINT guest_open(IAudinDevice *device, AudinReceive receive, void *receiver) {
    RDPAudin *mic = (RDPAudin *)device;
    if (!mic->frames || !receive || mic->open) return ERROR_INVALID_DATA;
    mic->open = sheprdr_media_guest_open_microphone(mic->session, mic->format.nSamplesPerSec,
                                                     mic->frames);
    if (!mic->open) return CHANNEL_RC_BAD_CHANNEL_HANDLE;
    mic->receive = receive;
    mic->receiver = receiver;
    return CHANNEL_RC_OK;
}

static UINT guest_close(IAudinDevice *device) {
    RDPAudin *mic = (RDPAudin *)device;
    sheprdr_media_guest_close(mic->session, SHEPRDR_MICROPHONE, mic->open);
    mic->open = 0;
    mic->next_silence_ms = 0;
    mic->frames = 0;
    mic->receive = NULL;
    mic->receiver = NULL;
    return CHANNEL_RC_OK;
}

UINT rdp_audin_register(PFREERDP_AUDIN_DEVICE_ENTRY_POINTS entry, RDPAudin *mic,
                        SheprdrMediaSession *session) {
    if (!session) return CHANNEL_RC_BAD_CHANNEL_HANDLE;
    *mic = (RDPAudin){.session = session, .device = {
        .FormatSupported = supported, .SetFormat = set_format,
        .Open = guest_open, .Close = guest_close, .Free = guest_close}};
    return entry->pRegisterAudinDevice(entry->plugin, &mic->device);
}

DWORD rdp_audin_service(RDPAudin *mic, uint64_t now_ms) {
    if (!mic->open) return INFINITE;
    const size_t bytes = mic->frames * sizeof(int16_t);
    BYTE pcm[SHEPRDR_MEDIA_MAX_AUDIO_BYTES];
    // Let the transport service input and channel changes even on a large burst.
    for (unsigned i = 0; i < 8; ++i) {
        uint64_t capture = sheprdr_media_status(mic->session, SHEPRDR_MICROPHONE).capture;
        if (capture) {
            mic->next_silence_ms = 0;
            if (!sheprdr_media_take(mic->session, SHEPRDR_MICROPHONE, capture, pcm, bytes, now_ms))
                return 100; // Check for a local stop even if the source goes quiet.
        } else {
            if (mic->next_silence_ms > now_ms) return (DWORD)(mic->next_silence_ms - now_ms);
            const uint32_t rate = mic->format.nSamplesPerSec;
            mic->next_silence_ms = now_ms + (1000u * mic->frames + rate - 1) / rate;
            memset(pcm, 0, bytes);
        }
        if (mic->receive(&mic->format, pcm, bytes, mic->receiver) != CHANNEL_RC_OK) {
            sheprdr_media_microphone_failed(mic->session);
            guest_close(&mic->device);
            return INFINITE;
        }
        if (!capture) return (DWORD)(mic->next_silence_ms - now_ms);
    }
    return 0;
}
