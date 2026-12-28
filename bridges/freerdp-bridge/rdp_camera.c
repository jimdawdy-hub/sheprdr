#include "rdp_camera.h"

// The pinned client keeps stream shutdown and sample error replies file-local.
// Compile it here so a local Stop uses the same cleanup as a guest Stop.
#include "camera_device_main.c"

static const char device_id[] = "SheprdrCamera";
enum { width = 640, height = 360, frame_bytes = width * height * 3 / 2 };
static const CAM_MEDIA_TYPE_DESCRIPTION nv12 = {
    .Format = CAM_MEDIA_FORMAT_NV12, .Width = width, .Height = height,
    .FrameRateNumerator = 15, .FrameRateDenominator = 1,
    .PixelAspectRatioNumerator = 1, .PixelAspectRatioDenominator = 1
};

struct RDPCamera {
    ICamHal hal;
    SheprdrMediaSession *session;
    uint64_t grant, open;
    CameraDevice *device;
    ICamHalSampleCapturedCallback receive;
    BYTE *frame;
};

static UINT enumerate(ICamHal *hal, ICamHalEnumCallback add, CameraPlugin *plugin,
                      GENERIC_CHANNEL_CALLBACK *channel) {
    RDPCamera *camera = (RDPCamera *)hal;
    SheprdrMediaStatus status = sheprdr_media_status(camera->session, SHEPRDR_CAMERA);
    if (status.state != SHEPRDR_MEDIA_READY && status.state != SHEPRDR_MEDIA_CAPTURING) return 0;
    if (camera->grant && camera->grant != status.grant) return 0;
    camera->grant = status.grant;
    return add(plugin, channel, device_id, "Sheprdr Camera") == CHANNEL_RC_OK ? 1 : 0;
}

static BOOL activate(ICamHal *hal, const char *id, CAM_ERROR_CODE *error) {
    RDPCamera *camera = (RDPCamera *)hal;
    SheprdrMediaStatus status = sheprdr_media_status(camera->session, SHEPRDR_CAMERA);
    if (camera->grant && status.grant == camera->grant && !strcmp(id, device_id)) return TRUE;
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
    // A format query can race Stop. This static list reveals no hardware.
    (void)hal;
    if (!*capacity || index || strcmp(id, device_id)) return -1;
    for (size_t i = 0; i < count; ++i) {
        if (pairs[i].inputFormat == nv12.Format && pairs[i].outputFormat == nv12.Format) {
            *types = nv12;
            *capacity = 1;
            return (INT16)i;
        }
    }
    return -1;
}

static UINT retire_stream(CameraDevice *device) {
    CameraDeviceStream *stream = &device->streams[0];
    ecam_dev_stop_stream(device, 0);
    while (stream->samplesRequested > 0) {
        stream->samplesRequested--;
        UINT result = ecam_dev_send_sample_error_response(device, stream->hSampleReqChannel,
                                                          0, CAM_ERROR_CODE_NotInitialized);
        if (result != CHANNEL_RC_OK) return result;
    }
    return CHANNEL_RC_OK;
}

static CAM_ERROR_CODE start(ICamHal *hal, CameraDevice *device, size_t index,
                            const CAM_MEDIA_TYPE_DESCRIPTION *type, ICamHalSampleCapturedCallback receive) {
    RDPCamera *camera = (RDPCamera *)hal;
    if (index || camera->open || !receive || memcmp(type, &nv12, sizeof(nv12)))
        return CAM_ERROR_CODE_InvalidMediaType;
    if (strcmp(device->deviceId, device_id)) return CAM_ERROR_CODE_ItemNotFound;
    camera->frame = malloc(frame_bytes);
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
        if (camera->device)
            return retire_stream(device) == CHANNEL_RC_OK ? CAM_ERROR_CODE_None : CAM_ERROR_CODE_UnexpectedError;
        camera->device = device;
        return CAM_ERROR_CODE_None;
    }
    camera->device = device;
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
    if (index || strcmp(id, device_id)) return CAM_ERROR_CODE_InvalidRequest;
    end_capture(camera);
    camera->device = NULL;
    return CAM_ERROR_CODE_None;
}

static CAM_ERROR_CODE release(ICamHal *hal) {
    free(hal);
    return CAM_ERROR_CODE_None;
}

UINT VCAPITYPE rdp_camera_entry(PFREERDP_CAMERA_HAL_ENTRY_POINTS entry) {
    RDPCamera *camera = calloc(1, sizeof(*camera));
    if (!camera) return CHANNEL_RC_NO_MEMORY;
    camera->hal = (ICamHal){.RequestDrivenCapture = TRUE,
        .Enumerate = enumerate, .Activate = activate, .Deactivate = deactivate,
        .GetMediaTypeDescriptions = formats, .StartStream = start, .StopStream = stop, .Free = release};
    UINT result = entry->pRegisterCameraHal(entry->plugin, &camera->hal);
    if (result != CHANNEL_RC_OK) free(camera);
    return result;
}

RDPCamera *rdp_camera_bind(IWTSPlugin *plugin, SheprdrMediaSession *session) {
    CameraPlugin *ecam = (CameraPlugin *)plugin;
    if (!session || ecam->initialized || !ecam->ihal || ecam->ihal->Enumerate != enumerate) return NULL;
    RDPCamera *camera = (RDPCamera *)ecam->ihal;
    if (camera->session) return NULL;
    camera->session = session;
    return camera;
}

UINT rdp_camera_send(RDPCamera *camera, uint64_t now_ms) {
    if (!camera->device) return CHANNEL_RC_OK;
    CameraDevice *device = camera->device;
    CameraDeviceStream *stream = &device->streams[0];
    SheprdrMediaStatus status = sheprdr_media_status(camera->session, SHEPRDR_CAMERA);
    if (status.grant != camera->grant) return retire_stream(device);
    // An unsolicited frame would sit in FreeRDP's pendingSample even after Stop.
    if (stream->samplesRequested <= 0) {
        if (camera->open && now_ms >= stream->lastSampleRequestTime &&
            now_ms - stream->lastSampleRequestTime >= ECAM_CAPTURE_IDLE_TIMEOUT_MS) {
            stream->captureRunning = FALSE;
            end_capture(camera);
        }
        return CHANNEL_RC_OK;
    }
    size_t size = sheprdr_media_take(camera->session, SHEPRDR_CAMERA, status.capture,
                                     camera->frame, frame_bytes, now_ms);
    if (size != frame_bytes) return CHANNEL_RC_OK;
    return camera->receive(device, 0, camera->frame, size);
}
