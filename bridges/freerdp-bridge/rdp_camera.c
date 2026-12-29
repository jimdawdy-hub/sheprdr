#include "rdp_camera.h"
#include <pthread.h>

// Use the pinned client's private stream teardown and checked announcement
// writer. Its default enumeration callback discards the write result.
#include "camera_device_main.c"
#undef TAG
#include "camera_device_enum_main.c"

static const char label[] = "Sheprdr Camera";
enum { width = 640, height = 360, frame_bytes = width * height * 3 / 2 };
static const CAM_MEDIA_TYPE_DESCRIPTION nv12 = {
    .Format = CAM_MEDIA_FORMAT_NV12, .Width = width, .Height = height,
    .FrameRateNumerator = 15, .FrameRateDenominator = 1,
    .PixelAspectRatioNumerator = 1, .PixelAspectRatioDenominator = 1
};

struct RDPCamera {
    ICamHal hal;
    RDPCamera **slot;
    SheprdrMediaSession *session;
    GENERIC_CHANNEL_CALLBACK *control;
    UINT announcement_error;
    uint64_t grant, open, serial;
    CameraDevice *device;
    CAM_MEDIA_TYPE_DESCRIPTION type;
    ICamHalSampleCapturedCallback receive;
    BYTE *frame;
};

static BOOL activate(ICamHal *hal, const char *id, CAM_ERROR_CODE *error) {
    RDPCamera *camera = (RDPCamera *)hal;
    SheprdrMediaStatus status = sheprdr_media_status(camera->session, SHEPRDR_CAMERA);
    if (camera->device && status.grant == camera->grant && !strcmp(id, camera->device->deviceId))
        return TRUE;
    *error = CAM_ERROR_CODE_NotInitialized;
    return FALSE;
}

static BOOL deactivate(ICamHal *hal, const char *id, CAM_ERROR_CODE *error) {
    (void)hal;
    (void)id;
    (void)error;
    return TRUE; // FreeRDP stops the stream before deactivation.
}

static INT16 formats(ICamHal *hal, const char *id, size_t index,
                     const CAM_MEDIA_FORMAT_INFO *pairs, size_t count,
                     CAM_MEDIA_TYPE_DESCRIPTION *types, size_t *capacity) {
    RDPCamera *camera = (RDPCamera *)hal;
    if (!*capacity || index || !camera->device || strcmp(id, camera->device->deviceId)) return -1;
    for (size_t i = 0; i < count; ++i) {
        if (pairs[i].inputFormat == camera->type.Format && pairs[i].outputFormat == camera->type.Format) {
            *types = camera->type;
            *capacity = 1;
            return (INT16)i;
        }
    }
    return -1;
}

static UINT retire_stream(CameraDevice *device) {
    CameraDeviceStream *stream = &device->streams[0];
    ecam_dev_stop_stream(device, 0);
    while (stream->samplesRequested > 0 && stream->hSampleReqChannel) {
        stream->samplesRequested--;
        UINT result = ecam_dev_send_sample_error_response(device, stream->hSampleReqChannel,
                                                          0, CAM_ERROR_CODE_NotInitialized);
        if (result != CHANNEL_RC_OK) return result;
    }
    return CHANNEL_RC_OK;
}

// A listener belongs to one grant. Closing an already opened channel can lag
// behind removal and even the next camera's Start. Leave it only error replies.
static UINT retired_request(IWTSVirtualChannelCallback *callback, wStream *data) {
    GENERIC_CHANNEL_CALLBACK *channel = (GENERIC_CHANNEL_CALLBACK *)callback;
    CameraPlugin *plugin = (CameraPlugin *)channel->plugin;
    const BYTE *message = Stream_ConstPointer(data);
    if (Stream_GetRemainingLength(data) >= 3 && message[1] == CAM_MSG_ID_SampleRequest) {
        CameraDevice retired = {.ecam = plugin};
        return ecam_dev_send_sample_error_response(&retired, channel, message[2],
                                                    CAM_ERROR_CODE_NotInitialized);
    }
    return ecam_channel_send_error_response(plugin, channel, CAM_ERROR_CODE_NotInitialized);
}

static UINT close_retired(IWTSVirtualChannelCallback *callback) {
    free(callback);
    return CHANNEL_RC_OK;
}

static void retire_channel(CameraDevice *device) {
    GENERIC_CHANNEL_CALLBACK *channel = device->hlistener->channel_callback;
    if (!channel) return;
    // Idle capture can leave a protocol stream open. A guest Stop can also
    // leave a sample request pointing at the channel being displaced.
    CameraDeviceStream *stream = &device->streams[0];
    if (stream->streaming) ecam_dev_stop_stream(device, 0);
    stream->hSampleReqChannel = NULL;
    stream->samplesRequested = 0;
    channel->plugin = &device->ecam->iface;
    channel->iface.OnDataReceived = retired_request;
    channel->iface.OnClose = close_retired;
}

static UINT close_device(IWTSVirtualChannelCallback *callback) {
    CameraDevice *device = (CameraDevice *)((GENERIC_CHANNEL_CALLBACK *)callback)->plugin;
    device->hlistener->channel_callback = NULL;
    return ecam_dev_on_close(callback);
}

static UINT connect_device(IWTSListenerCallback *listener, IWTSVirtualChannel *channel, BYTE *data,
                           BOOL *accept, IWTSVirtualChannelCallback **callback) {
    GENERIC_LISTENER_CALLBACK *incoming = (GENERIC_LISTENER_CALLBACK *)listener;
    CameraDevice *device = (CameraDevice *)incoming->plugin;
    RDPCamera *camera = (RDPCamera *)device->ihal;
    SheprdrMediaStatus status = sheprdr_media_status(camera->session, SHEPRDR_CAMERA);
    if (camera->open || status.grant != camera->grant || status.state != SHEPRDR_MEDIA_READY) {
        *accept = FALSE;
        return CHANNEL_RC_OK;
    }
    UINT result = ecam_dev_on_new_channel_connection(listener, channel, data, accept, callback);
    if (result == CHANNEL_RC_OK) {
        retire_channel(device);
        incoming->channel_callback = (GENERIC_CHANNEL_CALLBACK *)*callback;
        (*callback)->OnClose = close_device;
    }
    return result;
}

static void forget_device(RDPCamera *camera) {
    CameraDevice *device = camera->device;
    retire_channel(device);
    ecam_dev_destroy(device);
    camera->device = NULL;
    camera->grant = 0;
}

static UINT remove_device(RDPCamera *camera, bool notify) {
    CameraDevice *device = camera->device;
    UINT result = device->streams[0].streaming ? retire_stream(device) : CHANNEL_RC_OK;
    if (notify && camera->control) {
        // MS-RDPECAM 2.2.2.4 uses the negotiated version and the original channel name.
        BYTE message[CAM_HEADER_SIZE + sizeof(device->deviceId)] = {
            (BYTE)device->ecam->version, CAM_MSG_ID_DeviceRemovedNotification};
        size_t n = strlen(device->deviceId) + 1;
        memcpy(message + CAM_HEADER_SIZE, device->deviceId, n);
        IWTSVirtualChannel *control = camera->control->channel;
        UINT sent = control->Write(control, (ULONG)(CAM_HEADER_SIZE + n), message, NULL);
        if (result == CHANNEL_RC_OK) result = sent;
    }
    forget_device(camera);
    return result;
}

static UINT sync_device(RDPCamera *camera, SheprdrMediaStatus status, bool new_control) {
    if (camera->device && camera->grant != status.grant) {
        UINT result = remove_device(camera, !new_control);
        if (result != CHANNEL_RC_OK) return result;
    }
    if (!camera->control || (camera->device && !new_control) ||
        (status.state != SHEPRDR_MEDIA_READY && status.state != SHEPRDR_MEDIA_CAPTURING))
        return CHANNEL_RC_OK;

    CameraPlugin *plugin = (CameraPlugin *)camera->control->plugin;
    if (!camera->device) {
        char name[sizeof(camera->device->deviceId)];
        snprintf(name, sizeof(name), "SheprdrCamera%" PRIx64, ++camera->serial);
        camera->device = ecam_dev_create(plugin, name, label);
        if (!camera->device) return CHANNEL_RC_INITIALIZATION_ERROR;
        camera->device->hlistener->iface.OnNewChannelConnection = connect_device;
        camera->grant = status.grant;
        camera->type = nv12;
        if (status.video.width) {
            camera->type.Format = CAM_MEDIA_FORMAT_H264;
            camera->type.Flags = CAM_MEDIA_TYPE_DESCRIPTION_FLAG_DecodingRequired;
            camera->type.Width = status.video.width;
            camera->type.Height = status.video.height;
            camera->type.FrameRateNumerator = status.video.fps;
        }
        // A guest can query or start our single format before asking FreeRDP to list it.
        CameraDeviceStream *stream = &camera->device->streams[0];
        stream->formats = (CAM_MEDIA_FORMAT_INFO){camera->type.Format, camera->type.Format};
        stream->currMediaType = camera->type;
    }
    UINT result = ecam_send_device_added_notification(plugin, camera->control, label,
                                                      camera->device->deviceId);
    sheprdr_media_camera_announced(camera->session, camera->grant, result == CHANNEL_RC_OK);
    if (result != CHANNEL_RC_OK) forget_device(camera);
    return result;
}

static UINT close_control(IWTSVirtualChannelCallback *callback) {
    CameraPlugin *plugin = (CameraPlugin *)((GENERIC_CHANNEL_CALLBACK *)callback)->plugin;
    RDPCamera *camera = (RDPCamera *)plugin->ihal;
    if (camera->control == (GENERIC_CHANNEL_CALLBACK *)callback) {
        camera->control = NULL;
        sheprdr_media_camera_announced(camera->session, camera->grant, false);
    }
    return ecam_on_close(callback);
}

static UINT enumerate(ICamHal *hal, ICamHalEnumCallback add, CameraPlugin *plugin,
                      GENERIC_CHANNEL_CALLBACK *channel) {
    (void)add;
    (void)plugin;
    RDPCamera *camera = (RDPCamera *)hal;
    channel->iface.OnClose = close_control;
    camera->control = channel;
    // FreeRDP ignores the enumeration count. Report write errors on the worker.
    SheprdrMediaStatus status = sheprdr_media_status(camera->session, SHEPRDR_CAMERA);
    camera->announcement_error = sync_device(camera, status, true);
    return camera->device != NULL;
}

static bool matches(const CAM_MEDIA_TYPE_DESCRIPTION *a, const CAM_MEDIA_TYPE_DESCRIPTION *b) {
    return a->Format == b->Format && a->Width == b->Width && a->Height == b->Height &&
           a->FrameRateNumerator == b->FrameRateNumerator && a->FrameRateDenominator == b->FrameRateDenominator &&
           a->PixelAspectRatioNumerator == b->PixelAspectRatioNumerator &&
           a->PixelAspectRatioDenominator == b->PixelAspectRatioDenominator && a->Flags == b->Flags;
}

static CAM_ERROR_CODE start(ICamHal *hal, CameraDevice *device, size_t index,
                            const CAM_MEDIA_TYPE_DESCRIPTION *type, ICamHalSampleCapturedCallback receive) {
    RDPCamera *camera = (RDPCamera *)hal;
    if (index || camera->open || !receive || !matches(type, &camera->type))
        return CAM_ERROR_CODE_InvalidMediaType;
    if (device != camera->device) return CAM_ERROR_CODE_ItemNotFound;
    camera->frame = malloc(SHEPRDR_MEDIA_MAX_VIDEO_BYTES);
    if (!camera->frame) return CAM_ERROR_CODE_OutOfMemory;
    camera->open = sheprdr_media_guest_open_camera(camera->session, camera->grant);
    if (!camera->open) {
        free(camera->frame);
        camera->frame = NULL;
        if (sheprdr_media_status(camera->session, SHEPRDR_CAMERA).grant == camera->grant)
            return CAM_ERROR_CODE_NotInitialized;
        // Stop raced a start. An idle stream can answer the pending request
        // now. A first start must return before FreeRDP sets streaming, so
        // retire it on the next transport tick. Neither case opens a source.
        if (device->streams[0].streaming)
            return retire_stream(device) == CHANNEL_RC_OK ? CAM_ERROR_CODE_None : CAM_ERROR_CODE_UnexpectedError;
        return CAM_ERROR_CODE_None;
    }
    camera->receive = receive;
    return CAM_ERROR_CODE_None;
}

static void end_capture(RDPCamera *camera) {
    sheprdr_media_guest_close(camera->session, SHEPRDR_CAMERA, camera->open);
    camera->open = 0;
    camera->receive = NULL;
    free(camera->frame);
    camera->frame = NULL;
}

static CAM_ERROR_CODE stop(ICamHal *hal, const char *id, size_t index) {
    RDPCamera *camera = (RDPCamera *)hal;
    if (index || !camera->device || strcmp(id, camera->device->deviceId)) return CAM_ERROR_CODE_InvalidRequest;
    end_capture(camera);
    return CAM_ERROR_CODE_None;
}

static CAM_ERROR_CODE release(ICamHal *hal) {
    RDPCamera *camera = (RDPCamera *)hal;
    sheprdr_media_camera_wake(camera->session, NULL, NULL);
    if (camera->slot) *camera->slot = NULL;
    if (camera->device) forget_device(camera);
    if (camera->open) end_capture(camera);
    free(camera);
    return CAM_ERROR_CODE_None;
}

// The pinned format table is initialized lazily without a lock.
static void initialize_formats(void) {
    size_t count;
    const CAM_MEDIA_FORMAT_INFO *supported = getSupportedFormats(&count);
    (void)supported;
}

UINT VCAPITYPE rdp_camera_entry(PFREERDP_CAMERA_HAL_ENTRY_POINTS entry) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    if (pthread_once(&once, initialize_formats)) return CHANNEL_RC_INITIALIZATION_ERROR;
    RDPCamera *camera = calloc(1, sizeof(*camera));
    if (!camera) return CHANNEL_RC_NO_MEMORY;
    camera->hal = (ICamHal){.RequestDrivenCapture = TRUE,
        .Enumerate = enumerate, .Activate = activate, .Deactivate = deactivate,
        .GetMediaTypeDescriptions = formats, .StartStream = start, .StopStream = stop, .Free = release};
    UINT result = entry->pRegisterCameraHal(entry->plugin, &camera->hal);
    if (result != CHANNEL_RC_OK) free(camera);
    return result;
}

static void wake_worker(void *event) {
    SetEvent(event);
}

UINT rdp_camera_register(IDRDYNVC_ENTRY_POINTS *entries, RDPCamera **slot,
                         SheprdrMediaSession *session, HANDLE wake) {
    const ADDIN_ARGV *args = entries->GetPluginData(entries);
    if (!session || *slot || !args || args->argc != 2 || strcmp(args->argv[1], "sys:sheprdr"))
        return CHANNEL_RC_INITIALIZATION_ERROR;
    UINT result = rdpecam_DVCPluginEntry(entries);
    if (result != CHANNEL_RC_OK) return result;
    CameraPlugin *ecam = (CameraPlugin *)entries->GetPlugin(entries, RDPECAM_CHANNEL_NAME);
    if (!ecam || !ecam->ihal || ecam->ihal->Enumerate != enumerate)
        return CHANNEL_RC_INITIALIZATION_ERROR;
    RDPCamera *camera = (RDPCamera *)ecam->ihal;
    camera->slot = slot;
    *slot = camera;
    camera->session = session;
    sheprdr_media_camera_wake(session, wake_worker, wake);
    return CHANNEL_RC_OK;
}

UINT rdp_camera_send(RDPCamera *camera, uint64_t now_ms) {
    if (camera->announcement_error) return camera->announcement_error;
    SheprdrMediaStatus status = sheprdr_media_status(camera->session, SHEPRDR_CAMERA);
    UINT result = sync_device(camera, status, false);
    if (result != CHANNEL_RC_OK || !camera->device || !camera->open) return result;
    CameraDevice *device = camera->device;
    CameraDeviceStream *stream = &device->streams[0];
    // An unsolicited frame would sit in FreeRDP's pendingSample even after Stop.
    if (stream->samplesRequested <= 0) {
        if (now_ms >= stream->lastSampleRequestTime &&
            now_ms - stream->lastSampleRequestTime >= ECAM_CAPTURE_IDLE_TIMEOUT_MS) {
            stream->captureRunning = FALSE;
            end_capture(camera);
        }
        return CHANNEL_RC_OK;
    }
    size_t size = sheprdr_media_take(camera->session, SHEPRDR_CAMERA, status.capture,
                                     camera->frame, SHEPRDR_MEDIA_MAX_VIDEO_BYTES, now_ms);
    if (!size || (camera->type.Format == CAM_MEDIA_FORMAT_NV12 && size != frame_bytes))
        return CHANNEL_RC_OK;
    LONG pending = stream->samplesRequested;
    result = camera->receive(device, 0, camera->frame, size);
    // FreeRDP can report success after discarding a picture during conversion.
    if (result == CHANNEL_RC_OK && stream->samplesRequested == pending) return ERROR_INVALID_DATA;
    if (result == CHANNEL_RC_OK) sheprdr_media_camera_sent(camera->session, status.capture);
    return result;
}

DWORD rdp_camera_service(RDPCamera *camera, uint64_t now_ms) {
    if (!camera) return INFINITE;
    if (rdp_camera_send(camera, now_ms) != CHANNEL_RC_OK) {
        sheprdr_media_camera_failed(camera->session);
        if (camera->device) remove_device(camera, true);
        camera->announcement_error = CHANNEL_RC_OK;
        return INFINITE;
    }
    if (!camera->open) return INFINITE;
    CameraDeviceStream *stream = &camera->device->streams[0];
    if (stream->samplesRequested > 0) return INFINITE;
    uint64_t deadline = stream->lastSampleRequestTime + ECAM_CAPTURE_IDLE_TIMEOUT_MS;
    return deadline > now_ms ? (DWORD)(deadline - now_ms) : 0;
}
