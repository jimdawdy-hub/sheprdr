import AppKit
import Darwin

enum HostCommand {
    // Each workspace shares one lifetime across its value copies. Spawn, status checks and
    // reaping share the lock so stop cannot miss a new child or signal a reused group ID.
    final class Lifetime: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var children = Set<pid_t>()
        private var temporaryFiles: [String: () -> Void] = [:]

        func whileRunning<T>(_ work: () throws -> T) throws -> T {
            try lock.withLock {
                guard !stopped else { throw CancellationError() }
                try Task.checkCancellation()
                return try work()
            }
        }

        fileprivate func launch(_ spawn: (inout pid_t) -> Int32) throws -> pid_t {
            try whileRunning {
                var pid: pid_t = 0
                guard spawn(&pid) == 0, pid > 1 else { throw HostOperationError.commandFailed }
                children.insert(pid)
                return pid
            }
        }

        fileprivate func finish(_ pid: pid_t) {
            lock.withLock {
                if children.remove(pid) != nil { reap(pid) }
            }
        }

        func createTerminalFile(at path: String) throws -> FileHandle {
            try whileRunning {
                let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o700)
                guard fd >= 0 else { throw HostOperationError.terminalFailed }
                temporaryFiles[path] = { unlink(path) }
                return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            }
        }

        func createUploadFiles() throws -> (source: String, batch: URL) {
            try whileRunning {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                guard mkdir(folder.path, 0o700) == 0 else { throw HostOperationError.uploadFailed }
                let source = folder.appendingPathComponent("data").path
                let batch = folder.appendingPathComponent("batch")
                temporaryFiles[source] = { unlink(batch.path); unlink(source); rmdir(folder.path) }
                return (source, batch)
            }
        }

        func removeTemporaryFile(at path: String) {
            lock.withLock { temporaryFiles.removeValue(forKey: path)?() }
        }

        func stop() {
            lock.withLock {
                stopped = true
                for remove in temporaryFiles.values { remove() }
                temporaryFiles.removeAll()
                for pid in children { reap(pid) }
                children.removeAll()
            }
        }

        private func reap(_ pid: pid_t) {
            // The waitable leader pins this group even if its wrapper exited before SSH.
            guard (try? status(pid)) != nil else { return }
            kill(-pid, SIGKILL)
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
        }
    }

    private static func status(_ pid: pid_t) throws -> siginfo_t {
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) < 0 {
            if errno != EINTR { throw HostOperationError.commandFailed }
        }
        return info
    }

    /// A diagnostic can outlive its popover or settings window. Register before spawning.
    static func diagnostic(_ executable: URL, arguments: [String], timeout: Duration,
                           notifications: NotificationCenter, captureLimit: Int = 0,
                           environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> Data {
        let lifetime = Lifetime()
        let observer = notifications.addObserver(forName: NSApplication.willTerminateNotification,
                                                 object: nil, queue: nil) { _ in lifetime.stop() }
        defer { notifications.removeObserver(observer) }
        return try await withTaskCancellationHandler {
            let data = try await execute(executable, arguments: arguments, timeout: timeout, lifetime: lifetime,
                                         captureLimit: captureLimit, environment: environment.map { $0 + "=" + $1 })
            return try lifetime.whileRunning { data }
        } onCancel: {
            lifetime.stop()
        }
    }

    @discardableResult
    static func run(_ executable: URL, arguments: [String], timeout: Duration,
                    lifetime: Lifetime = Lifetime()) async throws -> Data {
        let environment = ProcessInfo.processInfo.environment
        let keys = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SSH_AUTH_SOCK"]
        var variables = keys.compactMap { key in environment[key].map { key + "=" + $0 } }
        variables.append("PATH=/usr/bin:/bin:/usr/sbin:/sbin")
        return try await execute(executable, arguments: arguments, timeout: timeout, lifetime: lifetime,
                                 captureLimit: 8192, environment: variables)
    }

    private static func execute(_ executable: URL, arguments: [String], timeout: Duration, lifetime: Lifetime,
                                captureLimit: Int, environment: [String]) async throws -> Data {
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
        let outputFD = captureLimit == 0 ? STDIN_FILENO : writer.fileDescriptor
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDWR, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, outputFD, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO) == 0
        else { throw HostOperationError.commandFailed }
        var envp = environment.map { strdup($0) }
        var argv = ([executable.path] + arguments).map { strdup($0) }
        defer {
            for argument in argv { free(argument) }
            for variable in envp { free(variable) }
        }
        guard !argv.contains(nil), !envp.contains(nil) else { throw HostOperationError.commandFailed }
        argv.append(nil)
        envp.append(nil)
        let pid = try lifetime.launch {
            posix_spawn(&$0, executable.path, &actions, &attributes, &argv, &envp)
        }
        defer { lifetime.finish(pid) }
        try? writer.close()
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let status = try lifetime.whileRunning { try Self.status(pid) }
            guard ContinuousClock.now < deadline else { throw HostOperationError.timedOut }
            let count = buffer.withUnsafeMutableBytes { read(reader.fileDescriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                guard output.count + count <= captureLimit else { throw HostOperationError.commandFailed }
                output.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count < 0 && errno == EINTR { continue }
            guard count == 0 || errno == EAGAIN else { throw HostOperationError.commandFailed }
            if status.si_pid == pid {
                guard status.si_code == CLD_EXITED, status.si_status == 0 else { throw HostOperationError.commandFailed }
                return output
            }
            // Drain a large status response without a full polling delay between pipe fills.
            let streaming = captureLimit > buffer.count && !output.isEmpty
            try await Task.sleep(for: .milliseconds(streaming ? 1 : 40))
        }
    }
}
