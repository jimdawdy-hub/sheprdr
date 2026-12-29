#ifndef SHEPRDR_RDP_CAMERA_H
#define SHEPRDR_RDP_CAMERA_H

#include "camera.h"
#include "sheprdr_media.h"

typedef struct RDPCamera RDPCamera;

UINT VCAPITYPE rdp_camera_entry(PFREERDP_CAMERA_HAL_ENTRY_POINTS entry);
// The plugin owns the camera and clears the worker's slot on termination.
UINT rdp_camera_register(IDRDYNVC_ENTRY_POINTS *entries, RDPCamera **slot,
                         SheprdrMediaSession *session, HANDLE wake);
DWORD rdp_camera_service(RDPCamera *camera, uint64_t now_ms);
// Run on the channel thread on grant changes (even without an open stream),
// frame arrival and idle timeout. This also reports initial announcement errors.
// Use GetTickCount64 for both submission and send timestamps.
UINT rdp_camera_send(RDPCamera *camera, uint64_t now_ms);

#endif
