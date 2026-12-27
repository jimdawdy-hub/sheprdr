#include "moonlight_ipc.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif

// Resolve from the running executable, never from PATH, the environment or cwd.
// CTest places the helper beside its executable outside of an app bundle.
static bool helper_path(char *result) {
    char path[PATH_MAX], resolved[PATH_MAX];
#ifdef __APPLE__
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) != 0) return false;
#else
    ssize_t size = readlink("/proc/self/exe", path, sizeof(path));
    if (size <= 0 || size >= (ssize_t)sizeof(path)) return false;
    path[size] = 0;
#endif
    if (!realpath(path, resolved)) return false;
    char *slash = strrchr(resolved, '/');
    if (!slash) return false;
    *slash = 0;
    const char *dir = strrchr(resolved, '/');
    const bool bundled = dir && !strcmp(dir, "/MacOS");
    int length = snprintf(result, PATH_MAX, "%s/%ssheprdr-moonlight-helper",
                          resolved, bundled ? "../Helpers/" : "");
    return length > 0 && length < PATH_MAX;
}

static bool spawn_helper(const char *path, int child, pid_t *pid) {
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    if (posix_spawn_file_actions_init(&actions) != 0) return false;
    if (posix_spawnattr_init(&attr) != 0) {
        posix_spawn_file_actions_destroy(&actions);
        return false;
    }
    char *const arguments[] = {"sheprdr-moonlight-helper", NULL};
    char *const environment[] = {NULL};
    bool spawned =
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT) == 0 &&
#endif
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0 &&
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0 &&
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 &&
        posix_spawn_file_actions_adddup2(&actions, child, ML_CHANNEL_FD) == 0 &&
        posix_spawn(pid, path, &actions, &attr, arguments, environment) == 0;
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    return spawned;
}

int ml_spawn(pid_t *pid) {
    char path[PATH_MAX];
    int pair[2];
    // Avoid creating even a transient child for a missing helper on macOS.
    if (!helper_path(path) || access(path, X_OK) != 0 || socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return -1;
    // Keep the source distinct from fd 3 and stdio even when the app was
    // launched with one of those descriptors closed.
    int child = fcntl(pair[1], F_DUPFD_CLOEXEC, ML_CHANNEL_FD + 1);
    close(pair[1]);
    const struct timeval timeout = {.tv_sec = 2};
    bool spawned = child >= 0 && fcntl(pair[0], F_SETFD, FD_CLOEXEC) == 0 &&
        setsockopt(pair[0], SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) == 0 &&
        setsockopt(child, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) == 0 &&
        spawn_helper(path, child, pid);
    if (child >= 0) close(child);
    if (!spawned) {
        close(pair[0]);
        return -1;
    }
    return pair[0];
}

// Sole owner of this child. Never signal a PID once waitpid reports ECHILD.
void ml_reap(pid_t pid) {
    const struct timespec delay = {.tv_nsec = 10000000};
    for (int i = 0; i < 150; i++) {
        pid_t result = waitpid(pid, NULL, WNOHANG);
        if (result == pid || (result < 0 && errno != EINTR)) return;
        nanosleep(&delay, NULL);
    }
    kill(pid, SIGKILL);
    while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
}
