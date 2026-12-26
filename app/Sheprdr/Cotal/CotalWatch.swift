import Darwin
import Foundation

@MainActor
final class CotalWatch {
    private struct Child {
        let id: UUID
        let process: Process
        let reader: DispatchSourceRead
        let exited: DispatchSemaphore
    }

    private let executable: URL
    private let space: String
    private let onOutput: (Data) -> Void
    private let onUnavailable: () -> Void
    private var child: Child?
    private var retry: Task<Void, Never>?
    private var nextDelay = 1
    private var started = false
    private(set) var lastIssue: CotalRoster.Issue?

    init(executable: URL, space: String, onOutput: @escaping (Data) -> Void, onUnavailable: @escaping () -> Void) {
        self.executable = executable
        self.space = space
        self.onOutput = onOutput
        self.onUnavailable = onUnavailable
    }

    func start() {
        guard !started else { return }
        started = true
        nextDelay = 1
        launch()
    }

    func stop() {
        started = false
        retry?.cancel()
        retry = nil
        retireChild()
    }

    func receivedConnectedSnapshot() {
        nextDelay = 1
    }

    private func launch() {
        guard started else { return }
        lastIssue = nil
        let pipe = Pipe()
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            unavailable(.readFailed)
            return
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["watch", "--space", space, "--view", "roster", "--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            unavailable(.launchFailed)
            return
        }
        try? pipe.fileHandleForWriting.close()

        let id = UUID()
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read(fd: fd, childID: id) }
        }
        reader.setCancelHandler { try? handle.close() }
        child = Child(id: id, process: process, reader: reader, exited: exited)
        reader.resume()
    }

    private func read(fd: Int32, childID: UUID) {
        guard let child, child.id == childID else { return }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            onOutput(Data(buffer.prefix(count)))
        } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            // EOF can precede the exit callback. Do not report a signal sent by our own cleanup.
            if count == 0 && child.process.isRunning {
                _ = child.exited.wait(timeout: .now() + .milliseconds(100))
            }
            let finished = !child.process.isRunning
            retireChild()
            guard count == 0 else { return unavailable(.readFailed) }
            guard finished else { return unavailable(.observerEnded) }
            let code = child.process.terminationStatus
            unavailable(child.process.terminationReason == .exit ? .watchExited(code) : .watchSignalled(code))
        }
    }

    // Foundation can reap a fast wrapper before getpgid. Only accept an inherited group
    // if a member's stdout is the other end of this particular watcher's pipe.
    private static func ownsWriter(in group: pid_t, readFD: Int32) -> Bool {
        var read = pipe_fdinfo()
        let size = Int32(MemoryLayout<pipe_fdinfo>.size)
        guard proc_pidfdinfo(getpid(), readFD, PROC_PIDFDPIPEINFO, &read, size) == size,
              read.pipeinfo.pipe_peerhandle != 0 else { return false }
        let filter = UInt32(PROC_PGRP_ONLY)
        let stride = MemoryLayout<pid_t>.stride
        let bytes = proc_listpids(filter, UInt32(group), nil, 0)
        guard bytes > 0, Int(bytes).isMultiple(of: stride) else { return false }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / stride)
        let written = proc_listpids(filter, UInt32(group), &pids, bytes)
        guard written > 0 else { return false }
        for pid in pids.prefix(Int(written) / stride) where pid > 1 {
            var write = pipe_fdinfo()
            if proc_pidfdinfo(pid, STDOUT_FILENO, PROC_PIDFDPIPEINFO, &write, size) == size,
               write.pipeinfo.pipe_handle == read.pipeinfo.pipe_peerhandle,
               getpgid(pid) == group { return true }
        }
        return false
    }

    private static func ownedTarget(for child: Child) -> pid_t? {
        let pid = child.process.processIdentifier
        guard pid > 1 else { return nil }
        let group = getpgid(pid)
        if group > 0 {
            guard child.process.isRunning else { return nil }
            return group == pid && group != getpgrp() ? -pid : pid
        }
        guard errno == ESRCH, pid != getpgrp(), kill(-pid, 0) == 0,
              ownsWriter(in: pid, readFD: Int32(child.reader.handle)),
              kill(pid, 0) == -1, errno == ESRCH else { return nil }
        return -pid
    }

    private func retireChild() {
        guard let child else { return }
        self.child = nil
        defer { child.reader.cancel() }
        guard let target = Self.ownedTarget(for: child) else { return }
        kill(target, SIGTERM)
        let timedOut = child.exited.wait(timeout: .now() + .milliseconds(100)) == .timedOut
        if Self.ownedTarget(for: child) == target {
            kill(target, SIGKILL)
        }
        if timedOut {
            _ = child.exited.wait(timeout: .now() + .milliseconds(250))
        }
    }

    private func unavailable(_ issue: CotalRoster.Issue) {
        lastIssue = issue
        onUnavailable()
        guard started else { return }
        let delay = nextDelay
        nextDelay = min(delay * 2, 8)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.retry = nil
            self?.launch()
        }
    }
}
