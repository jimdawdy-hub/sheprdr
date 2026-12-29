#include "media_peer.h"
#include <freerdp/channels/rdpecam.h>
#include <winpr/sysinfo.h>
#include "../rdp_session.c"

static UINT32 channel_id(IWTSVirtualChannel *channel) {
    (void)channel;
    return 1;
}

typedef struct {
    PeerListener listener, device;
    Peer peer;
    PeerChannel control, stream;
    char name[32];
    SheprdrRDPSession owner;
} Guest;

static UINT listen_camera(IWTSVirtualChannelManager *manager, const char *name, ULONG flags,
                          IWTSListenerCallback *callback, IWTSListener **listener) {
    Guest *guest = (Guest *)manager;
    if (guest->listener.incoming) {
        assert(strlen(name) < sizeof(guest->name));
        strcpy(guest->name, name);
        guest->device.expected_name = guest->name;
    }
    return peer_listen(manager, name, flags, callback, listener);
}

static UINT unlisten_camera(IWTSVirtualChannelManager *manager, IWTSListener *listener) {
    Guest *guest = (Guest *)manager;
    PeerListener *item = listener == &guest->device.listener ? &guest->device : &guest->listener;
    assert(listener == &item->listener && item->incoming);
    item->incoming = NULL;
    return CHANNEL_RC_OK;
}

static UINT reject_write(IWTSVirtualChannel *channel, ULONG size, const BYTE *data, void *reserved) {
    (void)channel;
    (void)size;
    (void)data;
    (void)reserved;
    return CHANNEL_RC_NOT_OPEN;
}

static void accept_version(Guest *guest) {
    BYTE version[] = {2, CAM_MSG_ID_SelectVersionResponse};
    assert(peer_send(&guest->control, version, sizeof(version)) == CHANNEL_RC_OK);
}

static void open_control(Guest *guest) {
    peer_open(&guest->listener, &guest->control);
    assert(guest->control.size == 2 && guest->control.data[1] == CAM_MSG_ID_SelectVersionRequest);
    accept_version(guest);
}

static void connect_guest(Guest *guest, SheprdrMediaSession *session, bool with_microphone) {
    SheprdrRDPSession *owner = &guest->owner;
    owner->camera = session;
    owner->microphone = with_microphone ? session : NULL;
    owner->instance = freerdp_new();
    owner->wake = CreateEvent(NULL, TRUE, FALSE, NULL);
    assert(owner->instance && owner->wake);
    owner->instance->ContextSize = sizeof(SessionContext);
    assert(freerdp_context_new(owner->instance));
    guest->peer.context = owner->instance->context;
    ((SessionContext *)guest->peer.context)->owner = owner;
    atomic_init(&owner->phase, SHEPRDR_RDP_READY);
    atomic_init(&owner->stopping, false);
    const SheprdrRDPOptions options = {.host = "localhost", .port = 3389, .width = 800, .height = 600,
        .camera = session, .microphone = owner->microphone};
    assert(configure(owner->instance, &options));
    rdpSettings *settings = guest->peer.context->settings;
    assert(freerdp_client_load_addins(guest->peer.context->channels, settings));
    assert(freerdp_settings_get_bool(settings, FreeRDP_AudioCapture) == with_microphone);
    assert((freerdp_dynamic_channel_collection_find(settings, AUDIN_CHANNEL_NAME) != NULL) == with_microphone);
    assert(freerdp_settings_get_bool(settings, FreeRDP_SynchronousDynamicChannels));
    const ADDIN_ARGV *args = freerdp_dynamic_channel_collection_find(settings, RDPECAM_CHANNEL_NAME);
    assert(args && args->argc == 2 && !strcmp(args->argv[1], "sys:sheprdr"));
    PDVC_PLUGIN_ENTRY load = WINPR_FUNC_PTR_CAST(freerdp_load_channel_addin_entry(
        RDPECAM_CHANNEL_NAME, NULL, NULL, FREERDP_ADDIN_CHANNEL_DYNAMIC), PDVC_PLUGIN_ENTRY);
    peer_load(&guest->peer, load, args->argc, args->argv);
    IWTSPlugin *plugin = guest->peer.plugin;
    assert(owner->video);
    guest->listener = (PeerListener){.manager = {.CreateListener = listen_camera,
        .DestroyListener = unlisten_camera, .GetChannelId = channel_id},
        .expected_name = RDPECAM_CONTROL_DVC_CHANNEL_NAME, .next = &guest->device};
    assert(plugin->Initialize(plugin, &guest->listener.manager) == CHANNEL_RC_OK);
    open_control(guest);
}

static void negotiate(Guest *guest, SheprdrMediaSession *session) {
    connect_guest(guest, session, false);
}

static void close_guest(Guest *guest) {
    if (guest->stream.callback) peer_close(&guest->stream);
    peer_close(&guest->control);
    IWTSPlugin *plugin = guest->peer.plugin;
    assert(plugin->Terminated(plugin) == CHANNEL_RC_OK);
    assert(!guest->listener.incoming && !guest->device.incoming);
    assert(!guest->owner.video);
    assert(freerdp_disconnect(guest->owner.instance));
    freerdp_context_free(guest->owner.instance);
    freerdp_free(guest->owner.instance);
    CloseHandle(guest->owner.wake);
}

static void request(PeerChannel *channel, CAM_MSG_ID id, CAM_MSG_ID response) {
    BYTE message[] = {2, (BYTE)id, 0};
    size_t size = id == CAM_MSG_ID_MediaTypeListRequest || id == CAM_MSG_ID_CurrentMediaTypeRequest ||
                  id == CAM_MSG_ID_SampleRequest ? 3 : 2;
    unsigned writes = channel->writes;
    assert(peer_send(channel, message, size) == CHANNEL_RC_OK);
    if (response == CAM_MSG_ID_Invalid) {
        if (channel->writes != writes)
            fprintf(stderr, "Expected a pending request %u, got immediate response %u\n", id, channel->data[1]);
        assert(channel->writes == writes);
    } else {
        assert(channel->writes == writes + 1 && channel->size >= 2 && channel->data[1] == response);
    }
}

static void open_format(PeerChannel *channel, const BYTE expected[26]) {
    request(channel, CAM_MSG_ID_MediaTypeListRequest, CAM_MSG_ID_MediaTypeListResponse);
    if (channel->size >= 3 && channel->data[2] != expected[0])
        fprintf(stderr, "Expected camera format %u, got %u\n", expected[0], channel->data[2]);
    assert(channel->size == 28 && !memcmp(channel->data + 2, expected, 26));
    BYTE open[29] = {2, CAM_MSG_ID_StartStreamsRequest, 0};
    memcpy(open + 3, channel->data + 2, 26);
    assert(peer_send(channel, open, sizeof(open)) == CHANNEL_RC_OK);
    assert(channel->size == 2 && channel->data[1] == CAM_MSG_ID_SuccessResponse);
}

static void open_stream(PeerChannel *channel) {
    const BYTE nv12[] = {CAM_MEDIA_FORMAT_NV12, 0x80,2,0,0, 0x68,1,0,0,
        15,0,0,0, 1,0,0,0, 1,0,0,0, 1,0,0,0, 0};
    open_format(channel, nv12);
}

static void start(Guest *guest) {
    request(&guest->stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    open_stream(&guest->stream);
}

static BYTE frame[640 * 360 * 3 / 2];

static void receive_frame(Guest *guest, SheprdrMediaSession *session, uint64_t capture) {
    PeerChannel *stream = &guest->stream;
    request(stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    unsigned before = stream->writes;
    assert(sheprdr_media_submit(session, SHEPRDR_CAMERA, capture, frame, sizeof(frame), 0));
    assert(rdp_camera_send(guest->owner.video, 250) == CHANNEL_RC_OK);
    assert(stream->writes == before);
    assert(sheprdr_media_submit(session, SHEPRDR_CAMERA, capture, frame, 1, 250));
    assert(rdp_camera_send(guest->owner.video, 250) == CHANNEL_RC_OK);
    assert(stream->writes == before);
    for (size_t i = 0; i < sizeof(frame); ++i) frame[i] = (BYTE)i;
    assert(sheprdr_media_submit(session, SHEPRDR_CAMERA, capture, frame, sizeof(frame), 260));
    assert(rdp_camera_send(guest->owner.video, 261) == CHANNEL_RC_OK);
    assert(stream->writes == before + 1 && stream->size == 3 + sizeof(frame));
    assert(stream->data[0] == 2 && stream->data[1] == CAM_MSG_ID_SampleResponse && !stream->data[2]);
    assert(!memcmp(stream->data + 3, frame, sizeof(frame)));
}

static void camera_failure(SheprdrMedia *media) {
    Guest guest = {0};
    SheprdrMediaSession *session = sheprdr_media_connect(media, "failure", 1);
    connect_guest(&guest, session, true);
    uint64_t mic = sheprdr_media_request(session, SHEPRDR_MICROPHONE, 2);
    assert(sheprdr_media_permission(session, SHEPRDR_MICROPHONE, mic, true));
    assert(sheprdr_media_guest_open_microphone(session, 48000, 480));
    uint64_t audio = sheprdr_media_status(session, SHEPRDR_MICROPHONE).capture;
    uint64_t grant = sheprdr_media_request(session, SHEPRDR_CAMERA, 7);
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    assert(rdp_camera_service(guest.owner.video, 1) == INFINITE);
    peer_open(&guest.device, &guest.stream);
    start(&guest);
    assert(rdp_camera_service(guest.owner.video, GetTickCount64()) <= ECAM_CAPTURE_IDLE_TIMEOUT_MS);
    uint64_t id = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(sheprdr_media_submit(session, SHEPRDR_CAMERA, id, frame, sizeof(frame), 2));
    guest.stream.channel.Write = reject_write;
    assert(rdp_camera_service(guest.owner.video, 3) == INFINITE);
    SheprdrMediaStatus status = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(!status.grant && !status.capture && status.unavailable);
    assert(!sheprdr_media_submit(session, SHEPRDR_CAMERA, id, frame, sizeof(frame), 4));
    if (guest.control.data[1] != CAM_MSG_ID_DeviceRemovedNotification)
        fprintf(stderr, "Expected removal after failed video write, got message %u\n", guest.control.data[1]);
    assert(!guest.device.incoming && guest.control.data[1] == CAM_MSG_ID_DeviceRemovedNotification);
    assert(atomic_load(&guest.owner.phase) == SHEPRDR_RDP_READY);
    assert(audio && sheprdr_media_status(session, SHEPRDR_MICROPHONE).capture == audio);
    int16_t samples[480] = {1};
    assert(sheprdr_rdp_submit_microphone(&guest.owner, audio, samples, 480, 4));
    close_guest(&guest);
    sheprdr_media_session_destroy(session);
}

static void stop_camera_only(SheprdrMedia *media) {
    Guest guest = {0};
    SheprdrMediaSession *session = sheprdr_media_connect(media, "camera-only", 1);
    negotiate(&guest, session);
    uint64_t grant = sheprdr_media_request(session, SHEPRDR_CAMERA, 7);
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    assert(rdp_camera_service(guest.owner.video, 1) == INFINITE);
    peer_open(&guest.device, &guest.stream);
    start(&guest);
    uint64_t capture = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(sheprdr_media_submit(session, SHEPRDR_CAMERA, capture, frame, sizeof(frame), 2));
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    sheprdr_rdp_begin_stop(&guest.owner);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).grant);
    assert(!sheprdr_media_submit(session, SHEPRDR_CAMERA, capture, frame, sizeof(frame), 3));
    assert(rdp_camera_service(guest.owner.video, 4) == INFINITE);
    assert(guest.stream.data[1] == CAM_MSG_ID_SampleErrorResponse);
    assert(!sheprdr_media_request(session, SHEPRDR_CAMERA, 8));
    close_guest(&guest);
    sheprdr_media_session_destroy(session);
}

static const BYTE hd[] = {CAM_MEDIA_FORMAT_H264, 0,5,0,0, 0xd0,2,0,0,
    30,0,0,0, 1,0,0,0, 1,0,0,0, 1,0,0,0, CAM_MEDIA_TYPE_DESCRIPTION_FLAG_DecodingRequired};
static const BYTE key[] = {0,0,0,1,0x67,1, 0,0,0,1,0x68,2, 0,0,0,1,0x65,3};

static void activate_without_format_list(Guest *guest, SheprdrMediaSession *session) {
    negotiate(guest, session);
    peer_open(&guest->device, &guest->stream);
    request(&guest->stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    request(&guest->stream, CAM_MSG_ID_StreamListRequest, CAM_MSG_ID_StreamListResponse);
}

static void before_media_type_list(SheprdrMediaSession *session) {
    uint64_t grant = sheprdr_media_request_camera(session, 1, (SheprdrCameraFormat){1280, 720, 30});
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));

    Guest invalid = {0};
    activate_without_format_list(&invalid, session);
    BYTE open[3 + sizeof(hd)] = {2, CAM_MSG_ID_StartStreamsRequest, 0};
    memcpy(open + 3, hd, sizeof(hd));
    open[4]++; // Width differs from the approved format.
    assert(peer_send(&invalid.stream, open, sizeof(open)) == ERROR_INVALID_DATA);
    assert(invalid.stream.data[1] == CAM_MSG_ID_ErrorResponse);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    close_guest(&invalid);

    Guest query = {0};
    activate_without_format_list(&query, session);
    BYTE current[] = {2, CAM_MSG_ID_CurrentMediaTypeRequest, 0};
    assert(peer_send(&query.stream, current, sizeof(current)) == CHANNEL_RC_OK);
    assert(query.stream.size == 2 + sizeof(hd) && query.stream.data[1] == CAM_MSG_ID_CurrentMediaTypeResponse);
    assert(!memcmp(query.stream.data + 2, hd, sizeof(hd)));
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    close_guest(&query);

    Guest direct = {0};
    activate_without_format_list(&direct, session);
    memcpy(open + 3, hd, sizeof(hd));
    assert(peer_send(&direct.stream, open, sizeof(open)) == CHANNEL_RC_OK);
    assert(direct.stream.size == 2 && direct.stream.data[1] == CAM_MSG_ID_SuccessResponse);
    assert(sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    close_guest(&direct);
    assert(sheprdr_media_stop(session, SHEPRDR_CAMERA, grant));
}

static void expect_revoked_open_rejected(Guest *guest) {
    PeerChannel duplicate = {0};
    BOOL accept = TRUE;
    IWTSListenerCallback *listener = guest->device.incoming;
    assert(listener->OnNewChannelConnection(listener, &duplicate.channel, NULL, &accept,
                                            &duplicate.callback) == CHANNEL_RC_OK);
    assert(!accept && !duplicate.callback);
}

static void expect_start_rejected(PeerChannel *channel) {
    BYTE open[3 + sizeof(hd)] = {2, CAM_MSG_ID_StartStreamsRequest, 0};
    memcpy(open + 3, hd, sizeof(hd));
    unsigned writes = channel->writes;
    assert(peer_send(channel, open, sizeof(open)) == CHANNEL_RC_OK);
    assert(channel->writes == writes + 1 && channel->data[1] == CAM_MSG_ID_ErrorResponse);
}

static void send_requested_keyframe(Guest *guest, PeerChannel *pictures, SheprdrMediaSession *session,
                                    uint64_t capture) {
    unsigned writes = pictures->writes;
    assert(sheprdr_media_submit_video(session, capture, 1, true, key, sizeof(key), 3));
    assert(rdp_camera_send(guest->owner.video, 4) == CHANNEL_RC_OK);
    assert(pictures->writes == writes + 1 && pictures->size == sizeof(key) + 3);
    assert(pictures->data[1] == CAM_MSG_ID_SampleResponse && !memcmp(pictures->data + 3, key, sizeof(key)));
}

typedef enum { before_start, after_start, repeated_stop } PictureChannelRetry;

static void restart_picture_channel(SheprdrMediaSession *session, PictureChannelRetry retry) {
    Guest guest = {0};
    PeerChannel pictures = {0};
    uint64_t grant = sheprdr_media_request_camera(session, 1, (SheprdrCameraFormat){1280, 720, 30});
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    activate_without_format_list(&guest, session);
    if (retry == before_start) peer_open(&guest.device, &pictures);
    open_format(&guest.stream, hd);
    if (retry != before_start) peer_open(&guest.device, &pictures);
    uint64_t previous = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(previous);

    // Stop before the first picture request or Stop twice after a completed request.
    if (retry == repeated_stop) {
        request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
        send_requested_keyframe(&guest, &pictures, session, previous);
        request(&guest.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    }
    request(&guest.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    open_format(&guest.stream, hd);
    uint64_t fresh = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(fresh && fresh != previous);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    send_requested_keyframe(&guest, &pictures, session, fresh);
    peer_close(&pictures);
    close_guest(&guest);
    assert(sheprdr_media_stop(session, SHEPRDR_CAMERA, grant));
}

static void windows_channels(SheprdrMediaSession *session, bool open_before_start) {
    Guest guest = {0};
    PeerChannel discovery = {0}, properties = {0}, pictures = {0};
    uint64_t grant = sheprdr_media_request_camera(session, 1, (SheprdrCameraFormat){1280, 720, 30});
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    negotiate(&guest, session);
    peer_open(&guest.device, &discovery);
    request(&discovery, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    request(&discovery, CAM_MSG_ID_StreamListRequest, CAM_MSG_ID_StreamListResponse);
    request(&discovery, CAM_MSG_ID_MediaTypeListRequest, CAM_MSG_ID_MediaTypeListResponse);
    request(&discovery, CAM_MSG_ID_CurrentMediaTypeRequest, CAM_MSG_ID_CurrentMediaTypeResponse);
    peer_open(&guest.device, &properties);
    request(&properties, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    request(&properties, CAM_MSG_ID_PropertyListRequest, CAM_MSG_ID_PropertyListResponse);
    peer_open(&guest.device, &guest.stream);
    request(&guest.stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    request(&guest.stream, CAM_MSG_ID_StreamListRequest, CAM_MSG_ID_StreamListResponse);
    request(&guest.stream, CAM_MSG_ID_PropertyListRequest, CAM_MSG_ID_PropertyListResponse);
    if (open_before_start) peer_open(&guest.device, &pictures);
    BYTE truncated[] = {2, CAM_MSG_ID_SampleRequest};
    assert(peer_send(&properties, truncated, sizeof(truncated)) == ERROR_INVALID_DATA);
    request(&properties, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    SheprdrMediaStatus totals = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(!totals.capture && !totals.video_starts && !totals.video_requested);
    assert(totals.video_requests == 1 && totals.video_refused == 1);
    open_format(&guest.stream, hd);
    uint64_t capture = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(capture);

    // The fourth channel can open either side of Start. Discovery and
    // property queries on the other channels do not make them recipients.
    if (!open_before_start) peer_open(&guest.device, &pictures);
    request(&discovery, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    request(&properties, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    totals = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(totals.video_starts == 1 && totals.video_requests == 5 && totals.video_refused == 4);
    assert(!totals.video_requested && !totals.video_total_sent);
    expect_start_rejected(&discovery);
    request(&discovery, CAM_MSG_ID_DeactivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    peer_close(&discovery);
    request(&properties, CAM_MSG_ID_PropertyListRequest, CAM_MSG_ID_PropertyListResponse);
    assert(sheprdr_media_status(session, SHEPRDR_CAMERA).capture == capture);
    send_requested_keyframe(&guest, &pictures, session, capture);

    assert(rdp_camera_send(guest.owner.video, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    uint64_t resumed = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(resumed && resumed != capture);
    send_requested_keyframe(&guest, &pictures, session, resumed);
    totals = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(totals.video_starts == 2 && totals.video_requests == 6 && totals.video_refused == 4);
    assert(totals.video_sent == 1 && totals.video_total_sent == 2);

    // Closing the picture channel cancels its requests without stopping the owner.
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    peer_close(&pictures);
    assert(sheprdr_media_status(session, SHEPRDR_CAMERA).capture == resumed);
    assert(rdp_camera_service(guest.owner.video, GetTickCount64()) <= ECAM_CAPTURE_IDLE_TIMEOUT_MS);
    peer_open(&guest.device, &pictures);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    PeerChannel unused = {0}, while_stopped = {0};
    peer_open(&guest.device, &unused);
    unsigned writes = pictures.writes;
    request(&guest.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    assert(pictures.writes == writes + 1 && pictures.data[1] == CAM_MSG_ID_SampleErrorResponse);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    peer_open(&guest.device, &while_stopped);

    // The same starter can use picture channels opened before or during Stop.
    open_format(&guest.stream, hd);
    uint64_t retry = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(retry && retry != resumed);
    assert(rdp_camera_send(guest.owner.video, 2) == CHANNEL_RC_OK);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).video_requested);
    request(&unused, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    peer_close(&unused);
    request(&while_stopped, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    peer_close(&while_stopped);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    send_requested_keyframe(&guest, &pictures, session, retry);
    totals = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(totals.video_starts == 3 && totals.video_sent == 1 && totals.video_total_sent == 3);

    // Retry after a completed request. A queued picture must not cross Stop.
    assert(sheprdr_media_submit_video(session, retry, 2, true, key, sizeof(key), 5));
    request(&guest.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    open_format(&guest.stream, hd);
    capture = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(capture && capture != retry);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    writes = pictures.writes;
    assert(rdp_camera_send(guest.owner.video, 6) == CHANNEL_RC_OK && pictures.writes == writes);
    send_requested_keyframe(&guest, &pictures, session, capture);

    // After idle release, Windows can repeat Start without sending Stop first.
    peer_open(&guest.device, &unused);
    assert(rdp_camera_send(guest.owner.video, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    open_format(&guest.stream, hd);
    uint64_t restarted = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(restarted && restarted != capture);
    request(&unused, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    peer_close(&unused);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    send_requested_keyframe(&guest, &pictures, session, restarted);

    // Deactivating either side breaks the pairing even if both remain open.
    request(&guest.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    request(&pictures, CAM_MSG_ID_DeactivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    open_format(&guest.stream, hd);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    peer_close(&pictures);
    peer_open(&guest.device, &pictures);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    request(&guest.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    request(&guest.stream, CAM_MSG_ID_DeactivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    request(&guest.stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    open_format(&guest.stream, hd);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    peer_close(&pictures);
    peer_open(&guest.device, &pictures);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    writes = pictures.writes;
    peer_close(&guest.stream);
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    assert(pictures.writes == writes + 1 && pictures.data[1] == CAM_MSG_ID_SampleErrorResponse);

    // A new stream must not inherit requests or a recipient from the old one.
    peer_open(&guest.device, &guest.stream);
    open_format(&guest.stream, hd);
    capture = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(capture && capture != resumed);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    send_requested_keyframe(&guest, &guest.stream, session, capture);
    assert(sheprdr_media_stop(session, SHEPRDR_CAMERA, grant));
    assert(rdp_camera_send(guest.owner.video, 5) == CHANNEL_RC_OK);
    request(&properties, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_ErrorResponse);
    request(&pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    request(&guest.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_ErrorResponse);
    peer_close(&properties);
    peer_close(&pictures);
    close_guest(&guest);
}

typedef enum { metadata_only, stopped_stream, released_idle } InactiveChannel;

static void replace_inactive_channel(SheprdrMediaSession *session, InactiveChannel state) {
    Guest guest = {0};
    PeerChannel old = {0}, old_pictures = {0};
    uint64_t grant = sheprdr_media_request_camera(session, 1, (SheprdrCameraFormat){1280, 720, 30});
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    negotiate(&guest, session);
    peer_open(&guest.device, &old);
    request(&old, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    if (state == metadata_only) {
        request(&old, CAM_MSG_ID_MediaTypeListRequest, CAM_MSG_ID_MediaTypeListResponse);
    } else {
        open_format(&old, hd);
        uint64_t id = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
        assert(id);
        peer_open(&guest.device, &old_pictures);
        request(&old_pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
        send_requested_keyframe(&guest, &old_pictures, session, id);
        if (state == stopped_stream) {
            request(&old, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
        } else {
            assert(rdp_camera_send(guest.owner.video, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
        }
    }
    assert(!sheprdr_media_status(session, SHEPRDR_CAMERA).capture);
    peer_open(&guest.device, &guest.stream);
    request(&guest.stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    open_format(&guest.stream, hd);
    uint64_t capture = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(capture);
    expect_start_rejected(&old);
    request(&old, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    if (old_pictures.callback) {
        request(&old_pictures, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
        peer_close(&old_pictures);
    }
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    request(&old, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_ErrorResponse);
    peer_close(&old);
    assert(sheprdr_media_status(session, SHEPRDR_CAMERA).capture == capture);
    send_requested_keyframe(&guest, &guest.stream, session, capture);
    close_guest(&guest);
    assert(sheprdr_media_stop(session, SHEPRDR_CAMERA, grant));
}

static void h264_passthrough(SheprdrMediaSession *session) {
    const BYTE delta[] = {0,0,0,1,0x41,4};
    Guest guest = {0};
    negotiate(&guest, session);
    uint64_t grant = sheprdr_media_request_camera(session, 1, (SheprdrCameraFormat){1280, 720, 30});
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_TIMEOUT);
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_OBJECT_0);
    assert(ResetEvent(guest.owner.wake));
    assert(rdp_camera_send(guest.owner.video, 1) == CHANNEL_RC_OK);
    peer_open(&guest.device, &guest.stream);
    request(&guest.stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    open_format(&guest.stream, hd);
    uint64_t capture = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(capture);
    expect_start_rejected(&guest.stream);
    assert(sheprdr_media_submit_video(session, capture, 1, true, key, sizeof(key), 2));
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_OBJECT_0);
    assert(rdp_camera_send(guest.owner.video, 3) == CHANNEL_RC_OK);
    SheprdrMediaStatus progress = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(progress.video_queued == 1 && !progress.video_requested && !progress.video_sent);
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(rdp_camera_send(guest.owner.video, 4) == CHANNEL_RC_OK);
    assert(guest.stream.size == sizeof(key) + 3 && guest.stream.data[1] == CAM_MSG_ID_SampleResponse);
    assert(!memcmp(guest.stream.data + 3, key, sizeof(key)));
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(sheprdr_media_submit_video(session, capture, 2, false, delta, sizeof(delta), 5));
    assert(rdp_camera_send(guest.owner.video, 6) == CHANNEL_RC_OK);
    assert(guest.stream.size == sizeof(delta) + 3 && !memcmp(guest.stream.data + 3, delta, sizeof(delta)));
    assert(rdp_camera_send(guest.owner.video, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
    progress = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(progress.video_queued == 2 && progress.video_requested && progress.video_sent == 2);
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    uint64_t fresh = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(fresh && fresh != capture);
    sheprdr_media_camera_sent(session, capture);
    // Polling twice for the same missing picture must count just one request.
    for (int i = 0; i < 2; ++i)
        assert(rdp_camera_send(guest.owner.video, 7) == CHANNEL_RC_OK);
    progress = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(!progress.video_queued && progress.video_requested && !progress.video_sent);
    assert(progress.video_starts == 2 && progress.video_requests == 3 && !progress.video_refused);
    assert(progress.video_total_sent == 2);
    assert(!sheprdr_media_submit_video(session, fresh, 3, false, delta, sizeof(delta), 7));
    assert(sheprdr_media_submit_video(session, fresh, 4, true, key, sizeof(key), 8));
    assert(ResetEvent(guest.owner.wake));
    assert(sheprdr_media_stop(session, SHEPRDR_CAMERA, grant));
    progress = sheprdr_media_status(session, SHEPRDR_CAMERA);
    assert(!progress.video_starts && !progress.video_requests && !progress.video_refused && !progress.video_total_sent);
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_OBJECT_0);
    assert(rdp_camera_send(guest.owner.video, 9) == CHANNEL_RC_OK);
    assert(guest.stream.data[1] == CAM_MSG_ID_SampleErrorResponse);
    assert(guest.control.data[1] == CAM_MSG_ID_DeviceRemovedNotification);
    close_guest(&guest);
}

static void terminate_before_disconnect(SheprdrMedia *media) {
    Guest guest = {0};
    SheprdrMediaSession *session = sheprdr_media_connect(media, "shutdown", 1);
    negotiate(&guest, session);
    peer_close(&guest.control);
    IWTSPlugin *plugin = guest.peer.plugin;
    assert(plugin->Terminated(plugin) == CHANNEL_RC_OK);
    uint64_t grant = sheprdr_media_request(session, SHEPRDR_CAMERA, 1);
    assert(grant && sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    assert(WaitForSingleObject(guest.owner.wake, 0) == WAIT_TIMEOUT);
    assert(freerdp_disconnect(guest.owner.instance));
    freerdp_context_free(guest.owner.instance);
    freerdp_free(guest.owner.instance);
    CloseHandle(guest.owner.wake);
    sheprdr_media_session_destroy(session);
}

int main(void) {
    assert(freerdp_register_addin_provider(load_addin, 0) == CHANNEL_RC_OK);
    SheprdrMedia *media = sheprdr_media_create();
    camera_failure(media);
    terminate_before_disconnect(media);
    stop_camera_only(media);
    SheprdrMediaSession *office = sheprdr_media_connect(media, "office", 1);
    SheprdrMediaSession *other = sheprdr_media_connect(media, "other", 1);
    before_media_type_list(office);
    restart_picture_channel(office, repeated_stop);
    restart_picture_channel(office, after_start);
    restart_picture_channel(office, before_start);
    windows_channels(office, false);
    windows_channels(office, true);
    h264_passthrough(office);
    replace_inactive_channel(office, released_idle);
    replace_inactive_channel(office, stopped_stream);
    replace_inactive_channel(office, metadata_only);
    const SheprdrMediaKind camera = SHEPRDR_CAMERA;
    uint64_t grant = sheprdr_media_request(office, camera, 7);
    Guest pending = {0}, selected = {0}, hidden = {0};
    negotiate(&pending, office);
    assert(rdp_camera_send(pending.owner.video, 0) == CHANNEL_RC_OK);
    assert(!pending.device.incoming && pending.control.writes == 1);
    assert(sheprdr_media_permission(office, camera, grant, true));
    assert(!sheprdr_media_status(office, camera).announced);
    assert(rdp_camera_send(pending.owner.video, 1) == CHANNEL_RC_OK);
    assert(sheprdr_media_status(office, camera).announced);
    if (pending.control.writes != 2)
        fprintf(stderr, "Expected one camera announcement after approval, got %u\n", pending.control.writes - 1);
    assert(pending.device.incoming && pending.control.writes == 2);
    assert(pending.control.data[1] == CAM_MSG_ID_DeviceAddedNotification);
    assert(rdp_camera_send(pending.owner.video, 2) == CHANNEL_RC_OK && pending.control.writes == 2);
    assert(sheprdr_media_stop(office, camera, grant));
    assert(!sheprdr_media_status(office, camera).announced);
    assert(rdp_camera_send(pending.owner.video, 3) == CHANNEL_RC_OK);
    assert(!pending.device.incoming && pending.control.writes == 3);
    assert(pending.control.data[0] == 2 && pending.control.data[1] == CAM_MSG_ID_DeviceRemovedNotification);
    assert(pending.control.size == 2 + strlen(pending.name) + 1);
    assert(!strcmp((const char *)pending.control.data + 2, pending.name));
    peer_close(&pending.control);
    grant = sheprdr_media_request(office, camera, 7);
    assert(sheprdr_media_permission(office, camera, grant, true));
    assert(rdp_camera_send(pending.owner.video, 4) == CHANNEL_RC_OK);
    assert(!sheprdr_media_status(office, camera).announced);
    assert(!pending.device.incoming);
    open_control(&pending);
    assert(sheprdr_media_status(office, camera).announced);
    assert(pending.control.writes == 2);
    close_guest(&pending);
    assert(!sheprdr_media_status(office, camera).announced);
    negotiate(&hidden, other);
    assert(!hidden.device.incoming && hidden.control.writes == 1);
    negotiate(&selected, office);
    assert(selected.device.incoming && selected.control.writes == 2);
    assert(selected.control.data[1] == CAM_MSG_ID_DeviceAddedNotification);
    const char label[] = "Sheprdr Camera";
    assert(selected.control.size == 2 + 2 * sizeof(label) + strlen(selected.name) + 1);
    for (size_t i = 0; i < sizeof(label); ++i) {
        assert(selected.control.data[2 + i * 2] == label[i] && !selected.control.data[3 + i * 2]);
    }
    assert(!strncmp(selected.name, "SheprdrCamera", strlen("SheprdrCamera")));
    assert(!strcmp((const char *)selected.control.data + 2 + 2 * sizeof(label), selected.name));
    assert(sheprdr_media_status(office, camera).state == SHEPRDR_MEDIA_READY);
    // The pinned client won't let two control channels coexist.
    IWTSListenerCallback *listener = selected.listener.incoming;
    PeerChannel duplicate = {0};
    BOOL accept = TRUE;
    assert(listener->OnNewChannelConnection(listener, &duplicate.channel, NULL, &accept,
                                            &duplicate.callback) == ERROR_DEVICE_ALREADY_ATTACHED);
    assert(!duplicate.callback && sheprdr_media_status(office, camera).announced);
    peer_close(&selected.control);
    assert(!sheprdr_media_status(office, camera).announced);
    open_control(&selected);
    assert(sheprdr_media_status(office, camera).announced);
    assert(selected.control.writes == 2 && selected.control.data[1] == CAM_MSG_ID_DeviceAddedNotification);
    peer_open(&selected.device, &selected.stream);
    start(&selected);
    uint64_t capture = sheprdr_media_status(office, camera).capture;
    assert(capture);
    receive_frame(&selected, office, capture);
    // A guest can leave the protocol stream up but stop asking for samples.
    assert(rdp_camera_send(selected.owner.video, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
    assert(sheprdr_media_status(office, camera).state == SHEPRDR_MEDIA_READY);
    request(&selected.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(!sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 261));
    capture = sheprdr_media_status(office, camera).capture;
    assert(capture);
    assert(sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 262));
    assert(rdp_camera_send(selected.owner.video, 263) == CHANNEL_RC_OK);
    assert(selected.stream.data[1] == CAM_MSG_ID_SampleResponse);
    request(&selected.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    assert(sheprdr_media_status(office, camera).state == SHEPRDR_MEDIA_READY);
    start(&selected);
    assert(!sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 270));
    capture = sheprdr_media_status(office, camera).capture;
    // The guest has no outstanding sample request. A transport tick must not
    // park a frame inside FreeRDP that a request after Stop can retrieve.
    assert(sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 270));
    assert(rdp_camera_send(selected.owner.video, 271) == CHANNEL_RC_OK);
    assert(sheprdr_media_stop(office, camera, grant));
    request(&selected.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    // A replacement device must not inherit the old camera's guest open, even
    // if its permission arrives before the transport handles the local Stop.
    const uint64_t old_grant = grant;
    grant = sheprdr_media_request(office, camera, 8);
    assert(sheprdr_media_permission(office, camera, grant, true));
    sheprdr_media_camera_requested(office, old_grant, true);
    sheprdr_media_camera_requested(other, grant, true);
    SheprdrMediaStatus replacement_status = sheprdr_media_status(office, camera);
    assert(replacement_status.state == SHEPRDR_MEDIA_READY);
    assert(!replacement_status.video_starts && !replacement_status.video_total_sent);
    assert(!replacement_status.video_requests && !replacement_status.video_refused);
    char old_name[sizeof(selected.name)];
    strcpy(old_name, selected.name);
    assert(rdp_camera_send(selected.owner.video, 272) == CHANNEL_RC_OK);
    assert(selected.stream.data[1] == CAM_MSG_ID_SampleErrorResponse);
    request(&selected.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    assert(selected.control.writes == 4 && hidden.control.writes == 1);
    assert(selected.control.data[1] == CAM_MSG_ID_DeviceAddedNotification);
    assert(selected.device.incoming && strcmp(old_name, selected.name));
    PeerChannel replacement = {0};
    peer_open(&selected.device, &replacement);
    request(&replacement, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    open_stream(&replacement);
    uint64_t next_capture = sheprdr_media_status(office, camera).capture;
    assert(next_capture && next_capture != capture);
    peer_close(&selected.control);
    open_control(&selected);
    assert(selected.control.writes == 2 && selected.control.data[1] == CAM_MSG_ID_DeviceAddedNotification);
    request(&selected.stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_ErrorResponse);
    request(&selected.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_ErrorResponse);
    peer_close(&selected.stream);
    assert(sheprdr_media_status(office, camera).capture == next_capture);
    request(&replacement, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(sheprdr_media_submit(office, camera, next_capture, frame, sizeof(frame), 273));
    assert(rdp_camera_send(selected.owner.video, 274) == CHANNEL_RC_OK);
    assert(replacement.data[1] == CAM_MSG_ID_SampleResponse);
    peer_close(&replacement);
    close_guest(&selected);
    Guest fresh = {0};
    negotiate(&fresh, office);
    peer_open(&fresh.device, &fresh.stream);
    start(&fresh);
    receive_frame(&fresh, office, sheprdr_media_status(office, camera).capture);
    assert(rdp_camera_send(fresh.owner.video, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
    sheprdr_media_stop_all(media);
    request(&fresh.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_SampleErrorResponse);
    assert(sheprdr_media_status(office, camera).state == SHEPRDR_MEDIA_OFF);
    close_guest(&fresh);
    close_guest(&hidden);
    grant = sheprdr_media_request(other, camera, 8);
    assert(sheprdr_media_permission(other, camera, grant, true));
    Guest moved = {0};
    negotiate(&moved, other);
    peer_open(&moved.device, &moved.stream);
    start(&moved);
    receive_frame(&moved, other, sheprdr_media_status(other, camera).capture);
    close_guest(&moved);
    assert(sheprdr_media_status(other, camera).state == SHEPRDR_MEDIA_READY);

    // Stop between activation and the guest choosing a format. The stale
    // request must get a sample error without starting capture or failing the channel.
    Guest late = {0};
    negotiate(&late, other);
    peer_open(&late.device, &late.stream);
    request(&late.stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    assert(sheprdr_media_stop(other, camera, grant));
    expect_revoked_open_rejected(&late);
    open_stream(&late.stream);
    request(&late.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(rdp_camera_send(late.owner.video, 300) == CHANNEL_RC_OK);
    assert(late.stream.data[1] == CAM_MSG_ID_SampleErrorResponse);
    assert(sheprdr_media_status(other, camera).state == SHEPRDR_MEDIA_OFF);
    close_guest(&late);

    Guest failed = {0};
    negotiate(&failed, other);
    failed.control.channel.Write = reject_write;
    grant = sheprdr_media_request(other, camera, 9);
    assert(sheprdr_media_permission(other, camera, grant, true));
    assert(rdp_camera_send(failed.owner.video, 301) == CHANNEL_RC_NOT_OPEN);
    assert(!failed.device.incoming);
    peer_close(&failed.control);
    peer_open(&failed.listener, &failed.control);
    failed.control.channel.Write = reject_write;
    accept_version(&failed);
    assert(rdp_camera_send(failed.owner.video, 302) == CHANNEL_RC_NOT_OPEN);
    assert(!failed.device.incoming);
    peer_close(&failed.control);
    open_control(&failed);
    assert(failed.device.incoming);
    failed.control.channel.Write = reject_write;
    assert(sheprdr_media_stop(other, camera, grant));
    assert(rdp_camera_send(failed.owner.video, 303) == CHANNEL_RC_NOT_OPEN);
    assert(!failed.device.incoming);
    close_guest(&failed);
    sheprdr_media_session_destroy(office);
    sheprdr_media_session_destroy(other);
    sheprdr_media_destroy(media);
    return 0;
}
