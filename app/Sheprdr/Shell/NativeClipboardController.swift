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

    private struct Child {
        let id: UUID
        let pid: pid_t
        let writer: FileHandle
        let reader: DispatchSourceRead
        let monitor: DispatchSourceProcess
        let exited: DispatchSemaphore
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

    func sendCurrent(to id: String) {
        guard peers.contains(id) else { return }
        send(.init(kind: "send", target: id))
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
        guard let pid = spawn(input: input.fileHandleForReading.fileDescriptor,
                              output: output.fileHandleForWriting.fileDescriptor) else {
            unavailable()
            return
        }
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()

        let id = UUID()
        let fd = reader.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read(fd: fd, id: id) }
        }
        source.setCancelHandler { try? reader.close() }
        let exited = DispatchSemaphore(value: 0)
        let monitor = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        monitor.setEventHandler { [weak self] in
            exited.signal()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.child?.id == id else { return }
                self.unavailable()
            }
        }
        statuses = ClipboardHelperStatusStream()
        child = Child(id: id, pid: pid, writer: writer, reader: source, monitor: monitor, exited: exited)
        source.resume()
        monitor.resume()
        if let focus { send(.init(kind: "focus", target: focus)) }
    }

    // Keep the helper in its own group and own its wait status even if a wrapper exits first.
    private func spawn(input: Int32, output: Int32) -> pid_t? {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0
        else { return nil }
        var argv = ([executable.path] + arguments).map { strdup($0) }
        defer { for argument in argv { free(argument) } }
        guard !argv.contains(nil) else { return nil }
        argv.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable.path, &actions, &attributes, &argv, environ) == 0, pid > 1 else { return nil }
        return pid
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
        defer { child.monitor.cancel() }
        let pid = child.pid
        guard pid != getpgrp() else { return }
        var status = siginfo_t()
        while waitid(P_PID, id_t(pid), &status, WEXITED | WNOHANG | WNOWAIT) < 0 {
            if errno != EINTR { return }
        }
        // The unreaped leader reserves this group ID while we stop any surviving SSH children.
        kill(-pid, SIGTERM)
        let timedOut = child.exited.wait(timeout: .now() + .milliseconds(100)) == .timedOut
        kill(-pid, SIGKILL)
        if timedOut { _ = child.exited.wait(timeout: .now() + .milliseconds(250)) }
        let result = waitpid(pid, nil, WNOHANG)
        if result == 0 || (result < 0 && errno == EINTR) {
            DispatchQueue.global(qos: .utility).async {
                while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
            }
        }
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
