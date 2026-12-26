import Darwin
import Foundation
import Network

enum DiscoveryTailnet {
    static var executable: URL? {
        [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/usr/bin/tailscale",
        ].first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static func status() async throws -> Data {
        guard let executable else { throw DiscoveryError.tailnetClientMissing }
        return try await StatusCommand(executable: executable).output()
    }

    private static func peers(from data: Data) throws -> [String: Status.Peer] {
        guard let status = try? JSONDecoder().decode(Status.self, from: data),
              status.backendState == "Running" else { throw DiscoveryError.tailnetUnavailable }
        return status.peers ?? [:]
    }

    static func path(to host: String, from data: Data) throws -> String? {
        let target = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let ipv4 = IPv4Address(target)
        let ipv6 = IPv6Address(target)
        let matches = try peers(from: data).values.filter { peer in
            if ipv4 != nil { return peer.addresses?.contains(target) == true }
            if let ipv6 { return peer.addresses?.contains { IPv6Address($0) == ipv6 } == true }
            let dns = peer.dnsName?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let short = dns?.split(separator: ".").first.map(String.init)
            return peer.hostname?.lowercased() == target || dns == target || short == target
        }
        guard matches.count == 1, let peer = matches.first else { return nil }
        guard let online = peer.online else { return "Peer status unknown" }
        guard online else { return "Peer offline" }
        guard peer.active == true else { return "Online, no active path" }
        if peer.currentAddress?.isEmpty == false { return "Direct" }
        if peer.relay?.isEmpty == false { return "Relayed" }
        return "Online, route unknown"
    }

    static func targets(from data: Data) throws -> [DiscoveryTarget] {
        var seen: Set<String> = []
        return try peers(from: data).sorted { $0.key < $1.key }.compactMap { _, peer in
            let addresses = peer.addresses ?? []
            guard let address = addresses.first(where: isTailnetIPv4) ?? addresses.first(where: isTailnetIPv6),
                  let host = DesktopDiscovery.normalizedAddress(address), seen.insert(host).inserted
            else { return nil }
            let dns = peer.dnsName.flatMap(DesktopDiscovery.normalizedAddress)
            let name = [dns, peer.hostname].compactMap { raw -> String? in
                guard let raw else { return nil }
                let label = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".")))
                guard !label.isEmpty, label.utf8.count <= 253, label.rangeOfCharacter(from: .controlCharacters) == nil,
                      IPv4Address(label) == nil, IPv6Address(label) == nil else { return nil }
                return label
            }.first
            return DiscoveryTarget(address: host, name: name)
        }
    }

    static func isTailnetAddress(_ address: String) -> Bool {
        isTailnetIPv4(address) || isTailnetIPv6(address)
    }

    private static func isTailnetIPv4(_ address: String) -> Bool {
        guard let octets = IPv4Address(address)?.rawValue else { return false }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }

    private static func isTailnetIPv6(_ address: String) -> Bool {
        guard let bytes = IPv6Address(address)?.rawValue else { return false }
        return bytes.prefix(6).elementsEqual([0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
    }

    private struct Status: Decodable {
        let backendState: String
        let peers: [String: Peer]?

        enum CodingKeys: String, CodingKey {
            case backendState = "BackendState"
            case peers = "Peer"
        }

        struct Peer: Decodable {
            let hostname: String?
            let dnsName: String?
            let addresses: [String]?
            let online: Bool?
            let active: Bool?
            let currentAddress: String?
            let relay: String?

            enum CodingKeys: String, CodingKey {
                case hostname = "HostName"
                case dnsName = "DNSName"
                case addresses = "TailscaleIPs"
                case online = "Online"
                case active = "Active"
                case currentAddress = "CurAddr"
                case relay = "Relay"
            }
        }
    }

    private final class StatusCommand: @unchecked Sendable {
        private let queue = DispatchQueue(label: "org.sheprdr.discovery.tailnet")
        private let process = Process()
        private let pipe = Pipe()
        private var reader: DispatchSourceRead?
        private var continuation: CheckedContinuation<Data, Error>?
        private var data = Data()
        private var cancelled = false
        private var reachedEOF = false
        private var exitCode: Int32?

        init(executable: URL) {
            process.executableURL = executable
            process.arguments = ["status", "--json"]
            var environment = ProcessInfo.processInfo.environment
            environment["TAILSCALE_BE_CLI"] = "1"
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
        }

        func output() async throws -> Data {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        guard !self.cancelled else { continuation.resume(throwing: CancellationError()); return }
                        self.continuation = continuation
                        self.start()
                    }
                }
            } onCancel: {
                self.queue.async {
                    self.cancelled = true
                    self.finish(.failure(CancellationError()))
                }
            }
        }

        private func start() {
            let handle = pipe.fileHandleForReading
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                finish(.failure(DiscoveryError.tailnetUnavailable))
                return
            }
            process.terminationHandler = { [weak self] process in
                let status = process.terminationStatus
                self?.queue.async { [weak self] in
                    self?.exitCode = status
                    self?.checkCompletion()
                }
            }
            do {
                try process.run()
            } catch {
                finish(.failure(DiscoveryError.tailnetUnavailable))
                return
            }
            try? pipe.fileHandleForWriting.close()
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readOutput(fd: fd) }
            source.setCancelHandler { try? handle.close() }
            reader = source
            source.resume()
            queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.finish(.failure(DiscoveryError.tailnetUnavailable)) }
        }

        private func readOutput(fd: Int32) {
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                guard data.count + count <= 8 * 1024 * 1024 else {
                    finish(.failure(DiscoveryError.tailnetUnavailable))
                    return
                }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                reader?.cancel()
                reachedEOF = true
                checkCompletion()
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                finish(.failure(DiscoveryError.tailnetUnavailable))
            }
        }

        private func checkCompletion() {
            guard let exitCode else { return }
            if exitCode != 0 {
                finish(.failure(DiscoveryError.tailnetUnavailable))
            } else if reachedEOF {
                finish(.success(data))
            }
        }

        private func finish(_ result: Result<Data, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            reader?.cancel()
            reader = nil
            process.terminationHandler = nil
            if process.isRunning { process.terminate() }
            continuation.resume(with: result)
        }
    }
}
