#include "sheprdr_rdp.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <winpr/input.h>

static struct {
    unsigned int count;
    uint32_t scan;
    bool down, repeat;
} forwarded;

// Stand in for the transport queue and observe the actual bridge entry point.
bool sheprdr_rdp_key(SheprdrRDPSession *session, uint32_t scan, bool down, bool repeat) {
    (void)session;
    forwarded.count++;
    forwarded.scan = scan;
    forwarded.down = down;
    forwarded.repeat = repeat;
    return true;
}

static void check_key(uint32_t key, bool extended, uint32_t scan, bool down, bool repeat) {
    const unsigned int previous_count = forwarded.count;
    if (!sheprdr_rdp_virtual_key(NULL, key, extended, down, repeat) ||
        forwarded.count != previous_count + 1 || forwarded.scan != scan ||
        forwarded.down != down || forwarded.repeat != repeat) {
        fprintf(stderr, "virtual key 0x%02" PRIx32 " (extended=%d) did not forward scan 0x%03" PRIx32 "\n",
                key, extended, scan);
        exit(1);
    }
}

int main(void) {
    check_key(VK_LWIN, true, 0x15b, true, false);
    check_key(VK_LWIN, true, 0x15b, false, false);
    check_key(VK_RWIN, true, 0x15c, true, false);
    check_key(VK_LEFT, true, 0x14b, true, true);
    check_key(VK_RCONTROL, true, 0x11d, false, false);
    check_key(VK_RMENU, true, 0x138, true, false);
    check_key(VK_DIVIDE, true, 0x135, true, false);
    check_key(VK_RETURN, true, 0x11c, true, false);
    check_key(VK_RETURN, false, 0x01c, true, false);
    check_key(VK_LSHIFT, false, 0x02a, true, false);
    check_key(VK_RSHIFT, false, 0x036, false, false);
    check_key(VK_KEY_P, false, 0x019, true, true);

    const unsigned int previous_count = forwarded.count;
    if (sheprdr_rdp_virtual_key(NULL, VK_LWIN, false, true, false) || forwarded.count != previous_count) {
        fputs("an unmapped virtual key reached the transport queue\n", stderr);
        return 1;
    }
    return 0;
}
