#ifndef SHEPRDR_MEDIA_H
#define SHEPRDR_MEDIA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SheprdrMedia SheprdrMedia;
typedef struct SheprdrMediaSession SheprdrMediaSession;
typedef enum { SHEPRDR_MICROPHONE, SHEPRDR_CAMERA } SheprdrMediaKind;
enum {
    SHEPRDR_MEDIA_MAX_AUDIO_BYTES = 4800 * sizeof(int16_t),
    SHEPRDR_MEDIA_MAX_VIDEO_BYTES = 1920 * 1080 * 2
};
typedef enum {
    SHEPRDR_MEDIA_OFF,
    SHEPRDR_MEDIA_WAITING,
    SHEPRDR_MEDIA_READY,
    SHEPRDR_MEDIA_CAPTURING
} SheprdrMediaState;

typedef struct {
    uint32_t width, height, fps;
} SheprdrCameraFormat;

typedef struct {
    SheprdrMediaState state;
    uint64_t device;  // Local opaque handle. Zero means no selection.
    uint64_t grant;   // Identifies one local request, including the permission prompt.
    uint64_t capture; // Nonzero only for the lifetime of one authorized guest open.
    uint32_t rate, frames; // Mono PCM sample rate and guest packet size for this capture.
    bool unavailable; // A microphone can reopen after failure. A camera needs a reconnect.
    uint64_t discarded_samples; // PCM expired or overwritten in this capture's transport queue.
    SheprdrCameraFormat video; // H.264 for this grant. Zero for uncompressed input.
    bool announced; // The camera announcement was sent on the negotiated channel.
    // Latest capture in this grant. Keep its totals when a guest stops or goes idle.
    bool video_requested; // The camera worker tried to take a picture for this capture.
    uint64_t video_queued, video_sent;
    // Totals for the current share, including guest restarts and idle resumes.
    uint64_t video_starts, video_requests, video_refused, video_total_sent;
} SheprdrMediaStatus;

// One controller per workspace. Drain callbacks before destroying a session,
// then destroy the controller after all its sessions.
SheprdrMedia *sheprdr_media_create(void);
void sheprdr_media_destroy(SheprdrMedia *media);
SheprdrMediaSession *sheprdr_media_connect(SheprdrMedia *media, const char *tile, uint64_t generation);
// Disconnect invalidates callbacks immediately. A newer generation does this
// automatically for the previous connection to the same tile.
void sheprdr_media_disconnect(SheprdrMediaSession *session);
void sheprdr_media_session_destroy(SheprdrMediaSession *session);
SheprdrMediaStatus sheprdr_media_status(SheprdrMediaSession *session, SheprdrMediaKind kind);

// Only a local action may request a device. Zero means the request was refused.
uint64_t sheprdr_media_request(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t device);
// Bind the requested H.264 size and frame rate to one local permission request.
uint64_t sheprdr_media_request_camera(SheprdrMediaSession *session, uint64_t device, SheprdrCameraFormat video);
// Install a signal-only callback for camera changes and new frames. It runs under
// the camera lock and must never reenter the controller. Disconnect unregisters it.
void sheprdr_media_camera_wake(SheprdrMediaSession *session, void (*wake)(void *), void *context);
bool sheprdr_media_permission(SheprdrMediaSession *session, SheprdrMediaKind kind,
                              uint64_t grant, bool allowed);
bool sheprdr_media_stop(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t grant);
void sheprdr_media_stop_all(SheprdrMedia *media);

// A microphone can stay open and silent while Off. A camera is advertised
// for one specific grant. Revoking that grant also retires its guest open.
uint64_t sheprdr_media_guest_open_microphone(SheprdrMediaSession *session, uint32_t rate,
                                              uint32_t frames);
void sheprdr_media_microphone_failed(SheprdrMediaSession *session);
void sheprdr_media_camera_failed(SheprdrMediaSession *session);
void sheprdr_media_camera_announced(SheprdrMediaSession *session, uint64_t grant, bool announced);
void sheprdr_media_camera_requested(SheprdrMediaSession *session, uint64_t grant, bool refused);
void sheprdr_media_camera_sent(SheprdrMediaSession *session, uint64_t capture);
uint64_t sheprdr_media_guest_open_camera(SheprdrMediaSession *session, uint64_t advertised_grant);
bool sheprdr_media_guest_close(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t open);

// Pass monotonic milliseconds and the capture ID saved when starting the source.
// A false submit drops just this packet. Check status to decide when to close.
// Submit any whole number of mono int16 samples, or one uncompressed video frame.
// Take returns one negotiated audio packet in order or the latest video frame.
// Early reads and short buffers leave data queued. Stop discards pending data.
bool sheprdr_media_submit(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t capture,
                          const void *data, size_t size, uint64_t recorded_ms);
// Skip input while a picture awaits delivery or a slow guest has no outstanding request.
bool sheprdr_media_video_ready(SheprdrMediaSession *session, uint64_t capture);
// Submit one H.264 Annex B picture in decoding order. Increment sequence for every
// encoded picture, including drops, starting at 1. A keyframe includes SPS, PPS
// and an IDR picture. Force a new keyframe after a rejected submission.
bool sheprdr_media_submit_video(SheprdrMediaSession *session, uint64_t capture, uint64_t sequence,
                                bool keyframe, const void *data, size_t size, uint64_t recorded_ms);
size_t sheprdr_media_take(SheprdrMediaSession *session, SheprdrMediaKind kind, uint64_t capture,
                          void *data, size_t capacity, uint64_t now_ms);

#ifdef __cplusplus
}
#endif
#endif
