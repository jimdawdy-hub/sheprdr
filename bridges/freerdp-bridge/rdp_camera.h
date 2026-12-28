#ifndef SHEPRDR_RDP_CAMERA_H
#define SHEPRDR_RDP_CAMERA_H

#include "camera.h"
#include "sheprdr_media.h"

typedef struct RDPCamera RDPCamera;

// Unlike AUDIN, the camera entry has no RDP context. Bind once between
// registration and initialization. The plugin owns the camera until Terminated.
UINT VCAPITYPE rdp_camera_entry(PFREERDP_CAMERA_HAL_ENTRY_POINTS entry);
RDPCamera *rdp_camera_bind(IWTSPlugin *plugin, SheprdrMediaSession *session);
// Serialize this with the FreeRDP channel callbacks. A capture callback only submits.
UINT rdp_camera_send(RDPCamera *camera, uint64_t now_ms);

#endif
