import Darwin
import Foundation

struct PipeProcess {
    let pid: pid_t
    private let group: pid_t
    private let monitor: DispatchSourceProcess
    private let exited = DispatchSemaphore(value: 0)

    init?(executable: URL, arguments: [String], input: Int32? = nil, output: Int32?, joining wrapper: PipeProcess? = nil,
          onExit: @escaping @MainActor () -> Void) {
        if let wrapper, wrapper.status()?.si_pid != wrapper.pid { return nil }
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        let stdin = input.map { posix_spawn_file_actions_adddup2(&actions, $0, STDIN_FILENO) }
            ?? posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        let stdout = output.map { posix_spawn_file_actions_adddup2(&actions, $0, STDOUT_FILENO) }
            ?? posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        guard stdin == 0, stdout == 0, posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, wrapper?.pid ?? 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0
        else { return nil }
        var argv = ([executable.path] + arguments).map { strdup($0) }
        defer { for argument in argv { free(argument) } }
        guard !argv.contains(nil) else { return nil }
        argv.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable.path, &actions, &attributes, &argv, environ) == 0, pid > 1 else { return nil }
        self.pid = pid
        group = wrapper?.pid ?? pid
        monitor = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        monitor.setEventHandler { [exited] in
            exited.signal()
            DispatchQueue.main.async { onExit() }
        }
        monitor.resume()
    }

    func status(reap: Bool = false) -> siginfo_t? {
        var info = siginfo_t()
        let options = WEXITED | WNOHANG | (reap ? 0 : WNOWAIT)
        while waitid(P_PID, id_t(pid), &info, options) < 0 {
            if errno != EINTR { return nil }
        }
        if reap && info.si_pid == pid { monitor.cancel() }
        return info
    }

    func exitAtEOF() -> siginfo_t? {
        // EOF can precede exit. Never report a signal sent by our own cleanup.
        _ = exited.wait(timeout: .now() + .milliseconds(100))
        guard let info = status(), info.si_pid == pid else { return nil }
        return info
    }

    func terminate() {
        defer { monitor.cancel() }
        guard group != getpgrp(), let info = status() else { return }
        // Our waitable child keeps the private group alive until both signals have been sent.
        kill(-group, SIGTERM)
        let timedOut = info.si_pid != pid && exited.wait(timeout: .now() + .milliseconds(100)) == .timedOut
        kill(-group, SIGKILL)
        if timedOut { _ = exited.wait(timeout: .now() + .milliseconds(250)) }
        let result = waitpid(pid, nil, WNOHANG)
        if result == 0 || (result < 0 && errno == EINTR) {
            DispatchQueue.global(qos: .utility).async { [pid] in
                while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
            }
        }
    }
}
