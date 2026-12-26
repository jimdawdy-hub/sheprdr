import Darwin
import Foundation

enum HostCommand {
    @discardableResult
    static func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + timeout
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let writer = pipe.fileHandleForWriting
        defer { try? reader.close(); try? writer.close() }
        guard fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw HostOperationError.commandFailed }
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
              posix_spawn_file_actions_adddup2(&actions, writer.fileDescriptor, STDOUT_FILENO) == 0,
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
        try? writer.close()
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw HostOperationError.timedOut }
            var status = siginfo_t()
            if waitid(P_PID, id_t(pid), &status, WEXITED | WNOHANG | WNOWAIT) < 0 {
                if errno == EINTR { continue }
                throw HostOperationError.commandFailed
            }
            let count = buffer.withUnsafeMutableBytes { read(reader.fileDescriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                guard output.count + count <= buffer.count else { throw HostOperationError.commandFailed }
                output.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count < 0 && errno == EINTR { continue }
            guard count == 0 || errno == EAGAIN else { throw HostOperationError.commandFailed }
            if status.si_pid == pid {
                guard status.si_code == CLD_EXITED, status.si_status == 0 else { throw HostOperationError.commandFailed }
                return output
            }
            try await Task.sleep(for: .milliseconds(40))
        }
    }
}
