#ifndef SHEPRDR_RDP_CAMERA_H
#define SHEPRDR_RDP_CAMERA_H

#include "camera.h"
#include "sheprdr_media.h"

typedef struct RDPCamera RDPCamera;

// Unlike AUDIN, the camera entry has no RDP context. Bind once between
// registration and initialization. Terminate the plugin before destroying
// the media session. Its camera pointer is invalid after Terminated.
UINT VCAPITYPE rdp_camera_entry(PFREERDP_CAMERA_HAL_ENTRY_POINTS entry);
RDPCamera *rdp_camera_bind(IWTSPlugin *plugin, SheprdrMediaSession *session);
// Run on the channel thread on grant changes (even without an open stream),
// frame arrival and idle timeout. This also reports initial announcement errors.
// Use GetTickCount64 for both submission and send timestamps.
UINT rdp_camera_send(RDPCamera *camera, uint64_t now_ms);

#endif
