import Darwin
import Foundation

@MainActor
final class CotalWatch {
    private struct Child {
        let id: UUID
        let process: Process
        let reader: DispatchSourceRead
    }

    private let executable: URL
    private let space: String
    private let onOutput: (Data) -> Void
    private let onUnavailable: () -> Void
    private var child: Child?
    private var retry: Task<Void, Never>?
    private var nextDelay = 1
    private var started = false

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
        let pipe = Pipe()
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            unavailable()
            return
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["watch", "--space", space, "--view", "roster", "--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            unavailable()
            return
        }
        try? pipe.fileHandleForWriting.close()

        let id = UUID()
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read(fd: fd, childID: id) }
        }
        reader.setCancelHandler { try? handle.close() }
        child = Child(id: id, process: process, reader: reader)
        reader.resume()
    }

    private func read(fd: Int32, childID: UUID) {
        guard child?.id == childID else { return }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            onOutput(Data(buffer.prefix(count)))
        } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            retireChild()
            unavailable()
        }
    }

    private func retireChild() {
        guard let child else { return }
        self.child = nil
        child.reader.cancel()
        if child.process.isRunning { child.process.terminate() }
    }

    private func unavailable() {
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
