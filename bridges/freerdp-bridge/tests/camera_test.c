#include "media_peer.h"
#include <freerdp/channels/rdpecam.h>
#include <winpr/sysinfo.h>
#include "../rdp_camera.h"

UINT VCAPITYPE rdpecam_DVCPluginEntry(IDRDYNVC_ENTRY_POINTS *entries);

static UINT32 channel_id(IWTSVirtualChannel *channel) {
    (void)channel;
    return 1;
}

static PVIRTUALCHANNELENTRY load_addin(LPCSTR name, LPCSTR subsystem, LPCSTR type, DWORD flags) {
    if (subsystem && !strcmp(name, RDPECAM_CHANNEL_NAME)) {
        assert(!strcmp(subsystem, "sheprdr"));
        return WINPR_FUNC_PTR_CAST(&rdp_camera_entry, PVIRTUALCHANNELENTRY);
    }
    return freerdp_channels_load_static_addin_entry(name, subsystem, type, flags);
}

typedef struct {
    PeerListener listener, device;
    Peer peer;
    PeerChannel control, stream;
    char name[32];
    RDPCamera *camera;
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

static void negotiate(Guest *guest, SheprdrMediaSession *session) {
    static char *args[] = {RDPECAM_CHANNEL_NAME, "sys:sheprdr"};
    peer_load(&guest->peer, rdpecam_DVCPluginEntry, ARRAYSIZE(args), args);
    IWTSPlugin *plugin = guest->peer.plugin;
    guest->camera = rdp_camera_bind(plugin, session);
    assert(guest->camera && !rdp_camera_bind(plugin, session));
    guest->listener = (PeerListener){.manager = {.CreateListener = listen_camera,
        .DestroyListener = unlisten_camera, .GetChannelId = channel_id},
        .expected_name = RDPECAM_CONTROL_DVC_CHANNEL_NAME, .next = &guest->device};
    assert(plugin->Initialize(plugin, &guest->listener.manager) == CHANNEL_RC_OK);
    open_control(guest);
}

static void close_guest(Guest *guest) {
    if (guest->stream.callback) peer_close(&guest->stream);
    peer_close(&guest->control);
    IWTSPlugin *plugin = guest->peer.plugin;
    assert(plugin->Terminated(plugin) == CHANNEL_RC_OK);
    assert(!guest->listener.incoming && !guest->device.incoming);
}

static void request(PeerChannel *channel, CAM_MSG_ID id, CAM_MSG_ID response) {
    BYTE message[] = {2, (BYTE)id, 0};
    size_t size = id == CAM_MSG_ID_MediaTypeListRequest || id == CAM_MSG_ID_SampleRequest ? 3 : 2;
    unsigned writes = channel->writes;
    assert(peer_send(channel, message, size) == CHANNEL_RC_OK);
    if (response == CAM_MSG_ID_Invalid) {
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
    assert(rdp_camera_send(guest->camera, 250) == CHANNEL_RC_OK);
    assert(stream->writes == before);
    assert(sheprdr_media_submit(session, SHEPRDR_CAMERA, capture, frame, 1, 250));
    assert(rdp_camera_send(guest->camera, 250) == CHANNEL_RC_OK);
    assert(stream->writes == before);
    for (size_t i = 0; i < sizeof(frame); ++i) frame[i] = (BYTE)i;
    assert(sheprdr_media_submit(session, SHEPRDR_CAMERA, capture, frame, sizeof(frame), 260));
    assert(rdp_camera_send(guest->camera, 261) == CHANNEL_RC_OK);
    assert(stream->writes == before + 1 && stream->size == 3 + sizeof(frame));
    assert(stream->data[0] == 2 && stream->data[1] == CAM_MSG_ID_SampleResponse && !stream->data[2]);
    assert(!memcmp(stream->data + 3, frame, sizeof(frame)));
}

static void h264_passthrough(SheprdrMediaSession *session) {
    const BYTE hd[] = {CAM_MEDIA_FORMAT_H264, 0,5,0,0, 0xd0,2,0,0,
        30,0,0,0, 1,0,0,0, 1,0,0,0, 1,0,0,0, CAM_MEDIA_TYPE_DESCRIPTION_FLAG_DecodingRequired};
    const BYTE key[] = {0,0,0,1,0x67,1, 0,0,0,1,0x68,2, 0,0,0,1,0x65,3};
    const BYTE delta[] = {0,0,0,1,0x41,4};
    Guest guest = {0};
    negotiate(&guest, session);
    uint64_t grant = sheprdr_media_request_camera(session, 1, (SheprdrCameraFormat){1280, 720, 30});
    assert(sheprdr_media_permission(session, SHEPRDR_CAMERA, grant, true));
    assert(rdp_camera_send(guest.camera, 1) == CHANNEL_RC_OK);
    peer_open(&guest.device, &guest.stream);
    request(&guest.stream, CAM_MSG_ID_ActivateDeviceRequest, CAM_MSG_ID_SuccessResponse);
    open_format(&guest.stream, hd);
    uint64_t capture = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(sheprdr_media_submit_video(session, capture, 1, true, key, sizeof(key), 2));
    assert(rdp_camera_send(guest.camera, 3) == CHANNEL_RC_OK);
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(rdp_camera_send(guest.camera, 4) == CHANNEL_RC_OK);
    assert(guest.stream.size == sizeof(key) + 3 && guest.stream.data[1] == CAM_MSG_ID_SampleResponse);
    assert(!memcmp(guest.stream.data + 3, key, sizeof(key)));
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(sheprdr_media_submit_video(session, capture, 2, false, delta, sizeof(delta), 5));
    assert(rdp_camera_send(guest.camera, 6) == CHANNEL_RC_OK);
    assert(guest.stream.size == sizeof(delta) + 3 && !memcmp(guest.stream.data + 3, delta, sizeof(delta)));
    assert(rdp_camera_send(guest.camera, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
    request(&guest.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    uint64_t fresh = sheprdr_media_status(session, SHEPRDR_CAMERA).capture;
    assert(fresh && fresh != capture);
    assert(!sheprdr_media_submit_video(session, fresh, 3, false, delta, sizeof(delta), 7));
    assert(sheprdr_media_submit_video(session, fresh, 4, true, key, sizeof(key), 8));
    assert(sheprdr_media_stop(session, SHEPRDR_CAMERA, grant));
    assert(rdp_camera_send(guest.camera, 9) == CHANNEL_RC_OK);
    assert(guest.stream.data[1] == CAM_MSG_ID_SampleErrorResponse);
    assert(guest.control.data[1] == CAM_MSG_ID_DeviceRemovedNotification);
    close_guest(&guest);
}

int main(void) {
    assert(freerdp_register_addin_provider(load_addin, 0) == CHANNEL_RC_OK);
    SheprdrMedia *media = sheprdr_media_create();
    SheprdrMediaSession *office = sheprdr_media_connect(media, "office", 1);
    SheprdrMediaSession *other = sheprdr_media_connect(media, "other", 1);
    h264_passthrough(office);
    const SheprdrMediaKind camera = SHEPRDR_CAMERA;
    uint64_t grant = sheprdr_media_request(office, camera, 7);
    Guest pending = {0}, selected = {0}, hidden = {0};
    negotiate(&pending, office);
    assert(rdp_camera_send(pending.camera, 0) == CHANNEL_RC_OK);
    assert(!pending.device.incoming && pending.control.writes == 1);
    assert(sheprdr_media_permission(office, camera, grant, true));
    assert(rdp_camera_send(pending.camera, 1) == CHANNEL_RC_OK);
    if (pending.control.writes != 2)
        fprintf(stderr, "Expected one camera announcement after approval, got %u\n", pending.control.writes - 1);
    assert(pending.device.incoming && pending.control.writes == 2);
    assert(pending.control.data[1] == CAM_MSG_ID_DeviceAddedNotification);
    assert(rdp_camera_send(pending.camera, 2) == CHANNEL_RC_OK && pending.control.writes == 2);
    assert(sheprdr_media_stop(office, camera, grant));
    assert(rdp_camera_send(pending.camera, 3) == CHANNEL_RC_OK);
    assert(!pending.device.incoming && pending.control.writes == 3);
    assert(pending.control.data[0] == 2 && pending.control.data[1] == CAM_MSG_ID_DeviceRemovedNotification);
    assert(pending.control.size == 2 + strlen(pending.name) + 1);
    assert(!strcmp((const char *)pending.control.data + 2, pending.name));
    peer_close(&pending.control);
    grant = sheprdr_media_request(office, camera, 7);
    assert(sheprdr_media_permission(office, camera, grant, true));
    assert(rdp_camera_send(pending.camera, 4) == CHANNEL_RC_OK);
    assert(!pending.device.incoming);
    open_control(&pending);
    assert(pending.control.writes == 2);
    close_guest(&pending);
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
    peer_close(&selected.control);
    open_control(&selected);
    assert(selected.control.writes == 2 && selected.control.data[1] == CAM_MSG_ID_DeviceAddedNotification);
    peer_open(&selected.device, &selected.stream);
    start(&selected);
    uint64_t capture = sheprdr_media_status(office, camera).capture;
    assert(capture);
    receive_frame(&selected, office, capture);
    // A guest can leave the protocol stream up but stop asking for samples.
    assert(rdp_camera_send(selected.camera, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
    assert(sheprdr_media_status(office, camera).state == SHEPRDR_MEDIA_READY);
    request(&selected.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(!sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 261));
    capture = sheprdr_media_status(office, camera).capture;
    assert(capture);
    assert(sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 262));
    assert(rdp_camera_send(selected.camera, 263) == CHANNEL_RC_OK);
    assert(selected.stream.data[1] == CAM_MSG_ID_SampleResponse);
    request(&selected.stream, CAM_MSG_ID_StopStreamsRequest, CAM_MSG_ID_SuccessResponse);
    assert(sheprdr_media_status(office, camera).state == SHEPRDR_MEDIA_READY);
    start(&selected);
    assert(!sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 270));
    capture = sheprdr_media_status(office, camera).capture;
    // The guest has no outstanding sample request. A transport tick must not
    // park a frame inside FreeRDP that a request after Stop can retrieve.
    assert(sheprdr_media_submit(office, camera, capture, frame, sizeof(frame), 270));
    assert(rdp_camera_send(selected.camera, 271) == CHANNEL_RC_OK);
    assert(sheprdr_media_stop(office, camera, grant));
    request(&selected.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    // A replacement device must not inherit the old camera's guest open, even
    // if its permission arrives before the transport handles the local Stop.
    grant = sheprdr_media_request(office, camera, 8);
    assert(sheprdr_media_permission(office, camera, grant, true));
    assert(sheprdr_media_status(office, camera).state == SHEPRDR_MEDIA_READY);
    char old_name[sizeof(selected.name)];
    strcpy(old_name, selected.name);
    assert(rdp_camera_send(selected.camera, 272) == CHANNEL_RC_OK);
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
    assert(rdp_camera_send(selected.camera, 274) == CHANNEL_RC_OK);
    assert(replacement.data[1] == CAM_MSG_ID_SampleResponse);
    peer_close(&replacement);
    close_guest(&selected);
    Guest fresh = {0};
    negotiate(&fresh, office);
    peer_open(&fresh.device, &fresh.stream);
    start(&fresh);
    receive_frame(&fresh, office, sheprdr_media_status(office, camera).capture);
    assert(rdp_camera_send(fresh.camera, GetTickCount64() + ECAM_CAPTURE_IDLE_TIMEOUT_MS) == CHANNEL_RC_OK);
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
    open_stream(&late.stream);
    request(&late.stream, CAM_MSG_ID_SampleRequest, CAM_MSG_ID_Invalid);
    assert(rdp_camera_send(late.camera, 300) == CHANNEL_RC_OK);
    assert(late.stream.data[1] == CAM_MSG_ID_SampleErrorResponse);
    assert(sheprdr_media_status(other, camera).state == SHEPRDR_MEDIA_OFF);
    close_guest(&late);

    Guest failed = {0};
    negotiate(&failed, other);
    failed.control.channel.Write = reject_write;
    grant = sheprdr_media_request(other, camera, 9);
    assert(sheprdr_media_permission(other, camera, grant, true));
    assert(rdp_camera_send(failed.camera, 301) == CHANNEL_RC_NOT_OPEN);
    assert(!failed.device.incoming);
    peer_close(&failed.control);
    peer_open(&failed.listener, &failed.control);
    failed.control.channel.Write = reject_write;
    accept_version(&failed);
    assert(rdp_camera_send(failed.camera, 302) == CHANNEL_RC_NOT_OPEN);
    assert(!failed.device.incoming);
    peer_close(&failed.control);
    open_control(&failed);
    assert(failed.device.incoming);
    failed.control.channel.Write = reject_write;
    assert(sheprdr_media_stop(other, camera, grant));
    assert(rdp_camera_send(failed.camera, 303) == CHANNEL_RC_NOT_OPEN);
    assert(!failed.device.incoming);
    close_guest(&failed);
    sheprdr_media_session_destroy(office);
    sheprdr_media_session_destroy(other);
    sheprdr_media_destroy(media);
    return 0;
}
