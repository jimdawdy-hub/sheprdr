#include "input.h"
#include <winpr/input.h>

int physicalKey(unsigned nativeCode) {
    // Qt exposes XKB keycodes on both Wayland and XCB.
    auto key = GetVirtualKeyCodeFromKeycode(nativeCode, WINPR_KEYCODE_TYPE_XKB);
    return key == VK_NONE ? 0 : int(key);
}
