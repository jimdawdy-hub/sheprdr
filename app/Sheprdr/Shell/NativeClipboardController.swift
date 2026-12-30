#if canImport(CSheprdrRDP)
import Darwin
import Foundation

@MainActor
final class NativeClipboardController {
    private struct Peer: Encodable {
        let id: String
        let target: String
        let kind: String
        let session: String?
    }

    private struct Push: Hashable {
        let target: String
        let revision: Int
    }

    private struct Child {
        let id: UUID
        let process: PipeProcess
        let writer: FileHandle
        let reader: DispatchSourceRead
    }

    private let executable: URL
    let arguments: [String]
    private let peers: Set<String>
    private let onStatus: (ClipboardHelperStatus) -> Void
    private var child: Child?
    private var retry: Task<Void, Never>?
    private var statuses = ClipboardHelperStatusStream()
    private var focus: String?
    private var delay = 1
    private var running = false
    private var results: [Push: String] = [:]

    init?(config: WorkspaceConfig, profiles: [WorkspaceConfig.Tile], executable: URL? = nil,
          onStatus: @escaping (ClipboardHelperStatus) -> Void) {
        guard config.clipboard.mode != "none" else { return nil }
        let configuredPeers = profiles.compactMap { tile -> Peer? in
            // RDP uses CLIPRDR even if the profile also has SSH for file transfer.
            guard tile.kind == .moonlight, let target = tile.sshTarget else { return nil }
            return Peer(id: tile.id, target: target, kind: tile.effectiveSessionType,
                        session: tile.clipboardSession)
        }
        guard !configuredPeers.isEmpty, let local = config.tiles.first(where: { $0.kind == .macAnchor }) else { return nil }
        let env = ProcessInfo.processInfo.environment
        let packaged = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("cliphub-mac")
        guard let executable = executable ?? env["SHEPRDR_CLIPHUB_MAC"].map({ URL(fileURLWithPath: $0) }) ?? packaged
        else { return nil }
        var arguments = ["--mode", config.clipboard.mode, "--max-bytes", String(config.clipboard.maxBytes), "--local", local.id]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for peer in configuredPeers {
            guard let payload = try? encoder.encode(peer) else { return nil }
            arguments += ["--peer", String(decoding: payload, as: UTF8.self)]
        }
        self.executable = executable
        self.arguments = arguments
        self.peers = Set(configuredPeers.map(\.id))
        self.onStatus = onStatus
    }

    deinit {
        retry?.cancel()
        if let child { Self.terminate(child) }
    }

    func start() {
        guard !running else { return }
        running = true
        launch()
    }

    func stop() {
        running = false
        retry?.cancel()
        retry = nil
        retire()
    }

    func setFocus(_ id: String?) {
        let id = id.flatMap { peers.contains($0) ? $0 : nil }
        guard focus != id else { return }
        focus = id
        send(.init(kind: "focus", target: id))
    }

    func sendCurrent(to id: String, revision: Int) {
        guard peers.contains(id) else { return }
        // Older helpers must reject the command instead of ignoring the revision.
        send(.init(kind: "send_at", target: id, revision: revision))
    }

    /// Returns once the guest confirms that its clipboard holds this Mac copy.
    func push(to id: String, revision: Int, timeout: Duration = .seconds(5)) async throws {
        guard let started = child?.id else { throw GuestPasteError.notDelivered }
        let push = Push(target: id, revision: revision)
        results[push] = nil
        sendCurrent(to: id, revision: revision)
        let deadline = ContinuousClock.now + timeout
        while results[push] == nil {
            guard child?.id == started else { throw GuestPasteError.notDelivered }
            guard ContinuousClock.now < deadline else { throw GuestPasteError.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
        switch results[push] {
        case "sent": return
        case "no_text": throw GuestPasteError.noText
        default: throw GuestPasteError.notDelivered
        }
    }

    private func launch() {
        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        guard setNonblocking(writer.fileDescriptor), setNonblocking(reader.fileDescriptor),
              fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            unavailable()
            return
        }
        let id = UUID()
        guard let process = PipeProcess(executable: executable, arguments: arguments,
                                        input: input.fileHandleForReading.fileDescriptor,
                                        output: output.fileHandleForWriting.fileDescriptor, onExit: { [weak self] in
            guard let self, self.child?.id == id else { return }
            self.unavailable()
        }) else {
            unavailable()
            return
        }
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()

        let fd = reader.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read(fd: fd, id: id) }
        }
        source.setCancelHandler { try? reader.close() }
        statuses = ClipboardHelperStatusStream()
        results.removeAll()
        child = Child(id: id, process: process, writer: writer, reader: source)
        source.resume()
        if let focus { send(.init(kind: "focus", target: focus)) }
    }

    private func setNonblocking(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
    }

    private func send(_ command: ClipboardHelperCommand) {
        guard let child, let bytes = try? command.line() else { return }
        let written = bytes.withUnsafeBytes { Darwin.write(child.writer.fileDescriptor, $0.baseAddress, $0.count) }
        if written != bytes.count { unavailable() }
    }

    private func read(fd: Int32, id: UUID) {
        guard child?.id == id else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            for status in statuses.append(Data(buffer.prefix(count))) {
                if status.state == "connected" || status.state == "focused" { delay = 1 }
                if let target = status.target, let revision = status.revision {
                    results[Push(target: target, revision: revision)] = status.state
                }
                onStatus(status)
                guard child?.id == id else { return }
            }
        } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
            unavailable()
        }
    }

    private func retire() {
        guard let child else { return }
        self.child = nil
        Self.terminate(child)
    }

    private nonisolated static func terminate(_ child: Child) {
        try? child.writer.close()
        child.reader.cancel()
        child.process.terminate()
    }

    private func unavailable() {
        retire()
        for peer in peers {
            onStatus(.init(target: peer, state: "helper_unavailable"))
            guard running, child == nil, retry == nil else { return }
        }
        let interval = delay
        delay = min(delay * 2, 8)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, let self else { return }
            retry = nil
            launch()
        }
    }
}
#endif
