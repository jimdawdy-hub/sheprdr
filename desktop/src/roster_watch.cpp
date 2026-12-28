#include "roster_watch.h"
#include <QDir>
#include <QScopeGuard>
#include <QSocketNotifier>
#include <fcntl.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern "C" {
#include <sys/pidfd.h>
}

namespace {
// Run only the configured executable, with separate arguments. A private
// process group also covers a wrapper that spawns the actual observer.
pid_t launch(const CotalSettings &settings, int writer) {
    auto path = settings.executable;
    if (path.startsWith("~/")) path = QDir::homePath() + path.mid(1);
    auto program = QFile::encodeName(path);
    QByteArrayList args{program, "watch", "--space", settings.space.toUtf8(), "--view", "roster", "--json"};
    QList<char *> argv;
    for (auto &a : args) argv << a.data();
    argv << nullptr;

    posix_spawnattr_t attributes;
    if (posix_spawnattr_init(&attributes)) return -1;
    auto freeAttributes = qScopeGuard([&] { posix_spawnattr_destroy(&attributes); });
    posix_spawn_file_actions_t actions;
    if (posix_spawn_file_actions_init(&actions)) return -1;
    auto freeActions = qScopeGuard([&] { posix_spawn_file_actions_destroy(&actions); });
    pid_t pid;
    if (posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP) ||
        posix_spawnattr_setpgroup(&attributes, 0) ||
        posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO) ||
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) ||
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) ||
        posix_spawn_file_actions_addclosefrom_np(&actions, 3) ||
        posix_spawn(&pid, program.constData(), &actions, &attributes, argv.data(), environ)) return -1;
    return pid;
}
}

RosterWatch::RosterWatch(const CotalSettings &settings)
    : settings(settings), stream(settings.space) {
    retry.setSingleShot(true);
    connect(&retry, &QTimer::timeout, this, &RosterWatch::start);
    eof.setSingleShot(true);
    connect(&eof, &QTimer::timeout, this, [this] { unavailable("The observer closed its output."); });
}

RosterWatch::~RosterWatch() { stop(); }

void RosterWatch::restart() {
    stop();
    delay = 1;
    stream = RosterStream(settings.space);
    emit changed();
    start();
}

void RosterWatch::start() {
    try {
        settings.validate();
    } catch (const QString &why) {
        stream.disconnected(why);
        emit changed();
        return;
    }
    int pipe[2];
    if (::pipe2(pipe, O_CLOEXEC) < 0) return unavailable("Cannot open the watch stream.");
    child = launch(settings, pipe[1]);
    close(pipe[1]);
    if (child < 0) {
        close(pipe[0]);
        return unavailable("Could not start Cotal. Check the executable in Settings.");
    }
    // Watch the leader separately. A descendant can keep stdout open after
    // the leader exits, or the leader can close stdout without exiting.
    int descriptor = pidfd_open(child, 0);
    if (descriptor < 0 || fcntl(pipe[0], F_SETFL, O_NONBLOCK) < 0) {
        if (descriptor >= 0) close(descriptor);
        close(pipe[0]);
        return unavailable("Cannot monitor the observer.");
    }
    output = new QSocketNotifier(pipe[0], QSocketNotifier::Read, this);
    connect(output, &QSocketNotifier::activated, this, &RosterWatch::readOutput);
    exitEvent = new QSocketNotifier(descriptor, QSocketNotifier::Read, this);
    connect(exitEvent, &QSocketNotifier::activated, this, &RosterWatch::exited);
}

void RosterWatch::readOutput() {
    if (sender() != output || child <= 0) return;
    char buffer[65536];
    auto n = ::read(output->socket(), buffer, sizeof buffer);
    if (n < 0) {
        if (errno == EINTR || errno == EAGAIN) return;
        return unavailable("Cannot read the watch stream.");
    }
    if (!n) {
        output->setEnabled(false);
        // Give the leader time to supply its exit status before retrying.
        eof.start(100);
        return;
    }
    stream.append({buffer, n});
    if (stream.current()) delay = 1;
    emit changed();
}

void RosterWatch::exited() {
    if (sender() != exitEvent || child <= 0) return;
    // Keep ownership of the group ID until any remaining writers are stopped.
    ::kill(-child, SIGKILL);
    char buffer[65536];
    for (;;) {
        auto n = ::read(output->socket(), buffer, sizeof buffer);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        stream.append({buffer, n});
    }
    if (stream.current()) delay = 1;
    int status = 0;
    while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    child = -1;
    if (WIFSIGNALED(status))
        return unavailable(QString("Signal %1 stopped the observer.").arg(WTERMSIG(status)));
    unavailable(WEXITSTATUS(status) ? QString("The observer exited with status %1.").arg(WEXITSTATUS(status)) : QString{});
}

void RosterWatch::stop() {
    retry.stop();
    eof.stop();
    for (auto notifier : {output, exitEvent}) {
        if (!notifier) continue;
        notifier->setEnabled(false);
        close(notifier->socket());
        notifier->deleteLater();
    }
    output = exitEvent = nullptr;
    if (child > 0) {
        ::kill(-child, SIGKILL);
        while (waitpid(child, nullptr, 0) < 0 && errno == EINTR) {}
        child = -1;
    }
}

void RosterWatch::unavailable(const QString &reason) {
    stop();
    stream.disconnected(reason);
    retry.start(delay * 1000);
    delay = qMin(8, delay * 2);
    emit changed();
}
