#include "moonlight_ipc.h"

#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

int main(void) {
    struct sockaddr_storage peer;
    socklen_t size = sizeof(peer);
    if (getpeername(ML_CHANNEL_FD, (struct sockaddr *)&peer, &size) != 0 || peer.ss_family != AF_UNIX ||
        fcntl(ML_CHANNEL_FD, F_SETFD, FD_CLOEXEC) != 0) return 1;
    int result = ml_serve(ML_CHANNEL_FD);
    close(ML_CHANNEL_FD);
    return result;
}
