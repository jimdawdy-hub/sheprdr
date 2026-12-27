import Darwin
import Foundation

enum HostOperationError: String, LocalizedError {
    case invalidTarget = "Enter an SSH alias or user@host destination."
    case invalidDirectory = "Choose an upload folder such as ~/Downloads or /srv/drop."
    case invalidFiles = "Choose readable local files. Folders and symbolic links can’t be uploaded."
    case duplicateUploadName = "Rename files with matching names. Capitalization alone isn’t enough."
    case uploadFailed = "Upload failed. Check SSH trust, sign-in and write access to the destination folder."
    case terminalFailed = "Couldn’t open the SSH session in Terminal."
    case commandFailed = "The host command failed. Check SSH access and host trust."
    case timedOut = "The host command timed out."
    case noMetrics = "Couldn’t read CPU and memory usage from the Linux host."
    case invalidMAC = "Enter a valid Wake-on-LAN MAC address."
    case wakeFailed = "Couldn’t broadcast the wake packet. Check the local network."

    var errorDescription: String? { rawValue }
}

enum HostService: Sendable {
    case xrdp, sunshine

    fileprivate var restartCommand: String {
        switch self {
        case .xrdp: return "sudo -n systemctl restart xrdp"
        case .sunshine: return "systemctl --user restart sunshine"
        }
    }
}

struct HostOperations: Sendable {
    var ssh = URL(fileURLWithPath: "/usr/bin/ssh")
    var sftp = URL(fileURLWithPath: "/usr/bin/sftp")
    var terminal = URL(fileURLWithPath: "/usr/bin/open")
    var sendWake: @Sendable (Data) throws -> Void = { try broadcast($0) }

    private let lifetime = HostCommand.Lifetime()

    func stop() { lifetime.stop() }

    private static let batchOptions = [
        "BatchMode=yes", "StrictHostKeyChecking=yes", "ControlMaster=no", "ControlPath=none",
        "ClearAllForwardings=yes", "ForwardAgent=no", "ForwardX11=no", "PermitLocalCommand=no",
        "ConnectTimeout=5", "ConnectionAttempts=1", "ServerAliveInterval=5", "ServerAliveCountMax=2",
    ].flatMap { ["-o", $0] }

    private func runSSH(target: String, command: String, timeout: Duration) async throws -> Data {
        guard WorkspaceConfig.isSSHTarget(target) else { throw HostOperationError.invalidTarget }
        let arguments = ["-T", "-n"] + Self.batchOptions + ["--", target, command]
        return try await HostCommand.run(ssh, arguments: arguments, timeout: timeout, lifetime: lifetime)
    }

    func restart(_ service: HostService, target: String) async throws {
        _ = try await runSSH(target: target, command: service.restartCommand, timeout: .seconds(15))
    }

    func telemetry(target: String) async throws -> HostTelemetry {
        let data = try await runSSH(target: target, command: HostTelemetry.command, timeout: .seconds(8))
        guard let metrics = HostTelemetry.parse(data) else { throw HostOperationError.noMetrics }
        return metrics
    }

    func openTerminal(target: String) async throws {
        try Task.checkCancellation()
        guard WorkspaceConfig.isSSHTarget(target) else { throw HostOperationError.invalidTarget }
        let script = """
        #!/bin/sh
        /bin/rm -f "$0"
        exec /usr/bin/ssh -o StrictHostKeyChecking=ask -o PermitLocalCommand=no -- '\(target)'

        """
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("Sheprdr-\(UUID()).command").path
        let handle = try lifetime.createTerminalFile(at: path)
        defer { lifetime.removeTemporaryFile(at: path) }
        do {
            try handle.write(contentsOf: Data(script.utf8))
            try handle.close()
            let deadline = ContinuousClock.now + .seconds(10)
            try await HostCommand.run(terminal, arguments: ["-b", "com.apple.Terminal", path],
                                      timeout: .seconds(10), lifetime: lifetime)
            // Launch Services can return before Terminal has opened the command.
            while try lifetime.whileRunning({ FileManager.default.fileExists(atPath: path) }) {
                guard ContinuousClock.now < deadline else { throw HostOperationError.terminalFailed }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if error is CancellationError { throw error }
            throw HostOperationError.terminalFailed
        }
    }

    static func isUploadDirectory(_ value: String) -> Bool {
        guard value.utf8.count < 4096,
              value.range(of: #"\A~?/(?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+/?\z"#,
                          options: .regularExpression) != nil else { return false }
        return !value.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    struct UploadIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    static func uploadIdentities(_ files: [URL]) async throws -> [UploadIdentity] {
        guard !files.isEmpty else { throw HostOperationError.invalidFiles }
        var names = Set<String>()
        return try files.map { file in
            try Task.checkCancellation()
            let path = file.path
            var info = stat()
            guard file.isFileURL, file.host?.isEmpty != false || file.host == "localhost",
                  path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil,
                  lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  FileManager.default.isReadableFile(atPath: path) else { throw HostOperationError.invalidFiles }
            let name = (path as NSString).lastPathComponent
            guard names.insert(name.folding(options: .caseInsensitive, locale: nil)).inserted else {
                throw HostOperationError.duplicateUploadName
            }
            return UploadIdentity(device: info.st_dev, inode: info.st_ino)
        }
    }

    func upload(files: [URL], to target: String, directory: String = "~/Downloads",
                expected: [UploadIdentity]? = nil, progress: @MainActor (Int, Int) -> Void) async throws {
        guard WorkspaceConfig.isSSHTarget(target) else { throw HostOperationError.invalidTarget }
        guard Self.isUploadDirectory(directory) else { throw HostOperationError.invalidDirectory }
        let selected = try await Self.uploadIdentities(files)
        if let expected, expected != selected { throw HostOperationError.invalidFiles }
        // SFTP batch cd treats a leading ~ literally. Resolve ~/ from the session's starting folder.
        let destination = directory.hasPrefix("~/") ? "." + directory.dropFirst() : directory
        for (index, file) in files.enumerated() {
            let local = try lifetime.createUploadFiles()
            defer { lifetime.removeTemporaryFile(at: local.source) }
            try stageUpload(file, selected: selected[index], at: local.source)
            let partial = ".sheprdr-\(UUID()).part"
            let final = "./" + (file.path as NSString).lastPathComponent
            let commands = try """
            @cd \(destination)
            @put \(Self.sftpPath(local.source)) \(partial)
            @rename \(partial) \(Self.sftpPath(final))

            """
            guard (try? Data(commands.utf8).write(to: local.batch, options: .withoutOverwriting)) != nil else {
                throw HostOperationError.uploadFailed
            }
            let arguments = ["-q", "-b", local.batch.path] + Self.batchOptions + ["--", target]
            do {
                try await HostCommand.run(sftp, arguments: arguments, timeout: .seconds(1800), lifetime: lifetime)
            } catch HostOperationError.commandFailed {
                throw HostOperationError.uploadFailed
            }
            try Task.checkCancellation()
            await progress(index + 1, files.count)
        }
    }

    private static func sftpPath(_ path: String) throws -> String {
        guard path.rangeOfCharacter(from: .controlCharacters) == nil else { throw HostOperationError.invalidFiles }
        let literal = path.replacingOccurrences(of: "\\", with: "\\\\", options: .literal)
            .replacingOccurrences(of: "\"", with: "\\\"", options: .literal)
        return "\"\(literal)\""
    }

    // sftp reopens its source by name. Give it a private snapshot of the verified descriptor.
    private func stageUpload(_ file: URL, selected: UploadIdentity, at path: String) throws {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw HostOperationError.invalidFiles }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
              current.st_dev == selected.device, current.st_ino == selected.inode
        else { throw HostOperationError.invalidFiles }

        // SFTP uses the source mode when creating the remote temporary file.
        let mode = 0o600 | (current.st_mode & S_IXUSR)
        // Cloning file flags such as immutable could prevent cleanup.
        if current.st_flags == 0, fclonefileat(fd, AT_FDCWD, path, 0) == 0 {
            guard chmod(path, mode) == 0 else { throw HostOperationError.uploadFailed }
            return
        }
        let copy = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard copy >= 0 else { throw HostOperationError.uploadFailed }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let output = FileHandle(fileDescriptor: copy, closeOnDealloc: true)
        do {
            while let chunk = try input.read(upToCount: 1 << 20) {
                try lifetime.whileRunning {}
                try output.write(contentsOf: chunk)
            }
            try output.close()
        } catch {
            if error is CancellationError { throw error }
            throw HostOperationError.uploadFailed
        }
    }

    static func isWakeMAC(_ value: String) -> Bool { macBytes(value) != nil }

    private static func macBytes(_ value: String) -> [UInt8]? {
        guard value.utf8.count == 17 else { return nil }
        let parts = value.split(separator: value.contains(":") ? ":" : "-", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        let bytes = parts.compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6, bytes[0] & 1 == 0, bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes
    }

    func wake(mac: String) async throws {
        try Task.checkCancellation()
        guard let bytes = Self.macBytes(mac) else { throw HostOperationError.invalidMAC }
        var packet = Data(repeating: 0xff, count: 6)
        for _ in 0..<16 { packet.append(contentsOf: bytes) }
        try sendWake(packet)
    }

    private static func broadcast(_ packet: Data) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw HostOperationError.wakeFailed }
        defer { close(fd) }
        var enable: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enable, socklen_t(MemoryLayout.size(ofValue: enable))) == 0
        else { throw HostOperationError.wakeFailed }
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = UInt16(9).bigEndian
        destination.sin_addr.s_addr = INADDR_BROADCAST
        let sent = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                packet.withUnsafeBytes { bytes in
                    sendto(fd, bytes.baseAddress, bytes.count, MSG_DONTWAIT, address, socklen_t(address.pointee.sa_len))
                }
            }
        }
        guard sent == packet.count else { throw HostOperationError.wakeFailed }
    }
}
