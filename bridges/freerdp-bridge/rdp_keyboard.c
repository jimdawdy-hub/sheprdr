#include "sheprdr_rdp.h"

#include <winpr/input.h>

bool sheprdr_rdp_virtual_key(SheprdrRDPSession *session, uint32_t key, bool extended,
                             bool down, bool repeat) {
    // WinPR uses the flag to select its extended table and returns it in the scan code.
    const DWORD virtual_key = key | (extended ? KBDEXT : 0);
    const DWORD scan = GetVirtualScanCodeFromVirtualKeyCode(virtual_key, WINPR_KBD_TYPE_IBM_ENHANCED);
    return scan != 0 && sheprdr_rdp_key(session, scan, down, repeat);
}
