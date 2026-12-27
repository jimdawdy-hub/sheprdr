import Darwin
import Foundation

@MainActor
final class CotalWatch {
    private struct Child {
        let id: UUID
        var process: PipeProcess
        let reader: DispatchSourceRead
        var handoff: (exit: siginfo_t, keepAlive: FileHandle)?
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
            let exit = count == 0 ? child.handoff?.exit ?? child.process.exitAtEOF() : nil
            retireChild()
            guard count == 0 else { return unavailable(.readFailed) }
            guard let exit else { return unavailable(.observerEnded) }
            unavailable(exit.si_code == CLD_EXITED ? .watchExited(exit.si_status) : .watchSignalled(exit.si_status))
        }
    }

    private func wrapperExited(id: UUID, fd: Int32) {
        guard let child, child.id == id else { return }
        var stream = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        if poll(&stream, 1, 0) > 0 && stream.revents & Int16(POLLHUP) != 0 { return }

        // Writers can leave redirected descendants. Keep a waitable member in the group before reaping its leader.
        let hold = Pipe()
        guard let owner = PipeProcess(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [],
                                      input: hold.fileHandleForReading.fileDescriptor, output: nil,
                                      joining: child.process, onExit: { [weak self] in
            guard let self, self.child?.id == id else { return }
            self.retireChild()
            self.unavailable(.observerEnded)
        }) else {
            retireChild()
            unavailable(.launchFailed)
            return
        }
        guard let exit = child.process.status(reap: true), exit.si_pid == child.process.pid else {
            owner.terminate()
            retireChild()
            unavailable(.observerEnded)
            return
        }
        self.child?.process = owner
        self.child?.handoff = (exit, hold.fileHandleForWriting)
    }

    private func retireChild() {
        guard let child else { return }
        self.child = nil
        Self.terminate(child)
    }

    private nonisolated static func terminate(_ child: Child) {
        child.reader.cancel()
        child.process.terminate()
    }

    private func unavailable(_ issue: CotalRoster.Issue) {
        lastIssue = issue
        onUnavailable()
        guard started, child == nil, retry == nil else { return }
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
