#include "input.h"
#include <winpr/input.h>

int physicalKey(unsigned nativeCode) {
    // Qt exposes XKB keycodes on both Wayland and XCB.
    auto key = GetVirtualKeyCodeFromKeycode(nativeCode, WINPR_KEYCODE_TYPE_XKB);
    return key == VK_NONE ? 0 : int(key);
}

int keyboardLocks(unsigned nativeModifiers) {
    // XKB Lock and Mod2 correspond to the RDP Caps and Num toggle flags.
    return ((nativeModifiers & 2) ? 4 : 0) | ((nativeModifiers & 16) ? 2 : 0);
}
