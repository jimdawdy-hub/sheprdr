import Darwin
import Foundation

@MainActor
final class CotalWatch {
    private struct Child {
        let id: UUID
        let process: PipeProcess
        let reader: DispatchSourceRead
        var inheritedExit: siginfo_t?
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

    deinit {
        retry?.cancel()
        if let child { Self.terminate(child) }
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

        let id = UUID()
        let arguments = ["watch", "--space", space, "--view", "roster", "--json"]
        guard let process = PipeProcess(executable: executable, arguments: arguments,
                                        output: pipe.fileHandleForWriting.fileDescriptor, onExit: { [weak self] in
            self?.wrapperExited(id: id, fd: fd)
        }) else {
            unavailable(.launchFailed)
            return
        }
        try? pipe.fileHandleForWriting.close()

        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read(fd: fd, childID: id) }
        }
        reader.setCancelHandler { try? handle.close() }
        child = Child(id: id, process: process, reader: reader)
        reader.resume()
    }

    private func read(fd: Int32, childID: UUID) {
        guard let child, child.id == childID else { return }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            onOutput(Data(buffer.prefix(count)))
        } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            let exit = count == 0 ? child.inheritedExit ?? child.process.exitAtEOF() : nil
            retireChild()
            guard count == 0 else { return unavailable(.readFailed) }
            guard let exit else { return unavailable(.observerEnded) }
            unavailable(exit.si_code == CLD_EXITED ? .watchExited(exit.si_status) : .watchSignalled(exit.si_status))
        }
    }

    // A wrapper can hand the live stream to a child. Reap it early only with proof of that handoff.
    private func wrapperExited(id: UUID, fd: Int32) {
        guard let child, child.id == id, Self.ownsWriter(in: child.process.pid, readFD: fd),
              let exit = child.process.status(reap: true), exit.si_pid == child.process.pid else { return }
        self.child?.inheritedExit = exit
    }

    private nonisolated static func ownsWriter(in group: pid_t, readFD: Int32) -> Bool {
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
        for pid in pids.prefix(Int(written) / stride) where pid > 1 && pid != group {
            var write = pipe_fdinfo()
            if proc_pidfdinfo(pid, STDOUT_FILENO, PROC_PIDFDPIPEINFO, &write, size) == size,
               write.pipeinfo.pipe_handle == read.pipeinfo.pipe_peerhandle,
               getpgid(pid) == group { return true }
        }
        return false
    }

    private func retireChild() {
        guard let child else { return }
        self.child = nil
        Self.terminate(child)
    }

    private nonisolated static func terminate(_ child: Child) {
        defer { child.reader.cancel() }
        guard child.inheritedExit != nil else { return child.process.terminate() }
        let pid = child.process.pid
        for signal in [SIGTERM, SIGKILL] {
            guard pid != getpgrp(), Self.ownsWriter(in: pid, readFD: Int32(child.reader.handle)),
                  kill(pid, 0) == -1, errno == ESRCH else { return }
            kill(-pid, signal)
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
