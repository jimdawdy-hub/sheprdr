import Darwin
import Foundation

enum HostCommand {
    static func run(_ executable: URL, arguments: [String], timeout: Duration) async throws {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + timeout
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw HostOperationError.commandFailed }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw HostOperationError.commandFailed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDWR, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO) == 0
        else { throw HostOperationError.commandFailed }
        let environment = ProcessInfo.processInfo.environment
        let keys = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SSH_AUTH_SOCK"]
        var envp = keys.compactMap { key in environment[key].map { key + "=" + $0 } }
            .map { strdup($0) }
        envp.append(strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
        var argv = ([executable.path] + arguments).map { strdup($0) }
        defer {
            for argument in argv { free(argument) }
            for variable in envp { free(variable) }
        }
        guard !argv.contains(nil), !envp.contains(nil) else { throw HostOperationError.commandFailed }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable.path, &actions, &attributes, &argv, &envp) == 0,
              pid > 1 else { throw HostOperationError.commandFailed }

        // Keep the leader waitable until cleanup so a wrapper cannot orphan its SSH child or lose its group ID.
        defer {
            kill(-pid, SIGKILL)
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
        }
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw HostOperationError.timedOut }
            var status = siginfo_t()
            if waitid(P_PID, id_t(pid), &status, WEXITED | WNOHANG | WNOWAIT) < 0 {
                if errno == EINTR { continue }
                throw HostOperationError.commandFailed
            }
            if status.si_pid == pid {
                guard status.si_code == CLD_EXITED, status.si_status == 0 else { throw HostOperationError.commandFailed }
                return
            }
            try await Task.sleep(for: .milliseconds(40))
        }
    }
}
