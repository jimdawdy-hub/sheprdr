import Foundation
import Network

enum ConnectionProbe {
    enum TCP: String {
        case open = "Open"
        case refused = "Connection refused"
        case unreachable = "Unreachable"
        case dnsFailure = "Host name not found"
        case timedOut = "Timed out"
        case cancelled = "Canceled"
    }

    struct Report {
        let ping: Bool
        let rdp: TCP
        let sunshine: TCP
        let ssh: TCP
        let path: String

        func description(kind: WorkspaceConfig.Kind, rdpPort: UInt16) -> String {
            let service = kind == .rdp ? "RDP" : "Sunshine"
            let advice: String
            switch kind == .rdp ? rdp : sunshine {
            case .open: advice = "The \(service) port is open. Check the sign-in or trust settings if the connection still fails."
            case .refused: advice = "Start the \(service) service or check its port."
            case .timedOut: advice = "Check that the host is awake and the firewall allows \(service)."
            case .unreachable: advice = "Check the host address and your network connection."
            case .dnsFailure: advice = "Check the host name and DNS settings."
            case .cancelled: advice = "Canceled."
            }
            return """
            \(advice)

            Ping (ICMP)  ·  \(ping ? "Reply received" : "No reply, possibly blocked")
            RDP \(rdpPort)  ·  \(rdp.rawValue)
            Sunshine 47989  ·  \(sunshine.rawValue)
            SSH 22  ·  \(ssh.rawValue)
            Tailscale  ·  \(path)
            """
        }
    }

    static func report(for tile: WorkspaceConfig.Tile) async throws -> String {
        try Task.checkCancellation()
        guard let host = tile.host.flatMap(DesktopDiscovery.normalizedAddress) else { throw DiscoveryError.invalidAddress }
        guard let port = UInt16(exactly: tile.port ?? 3389), port > 0 else { throw DiscoveryError.invalidPort }
        async let echo = ping(host: host)
        async let rdp = tcp(host: host, port: port)
        async let sunshine = tcp(host: host, port: 47989)
        async let ssh = tcp(host: host, port: 22)
        async let path = tailnetPath(host: host)
        let report = await Report(ping: echo, rdp: rdp, sunshine: sunshine, ssh: ssh, path: path)
        try Task.checkCancellation()
        return report.description(kind: tile.kind, rdpPort: port)
    }

    private static func tailnetPath(host: String) async -> String {
        if (IPv4Address(host) != nil || IPv6Address(host) != nil) && !DiscoveryTailnet.isTailnetAddress(host) {
            return "Not a Tailscale address"
        }
        do {
            let status = try await DiscoveryTailnet.status()
            return try DiscoveryTailnet.path(to: host, from: status) ?? "No matching peer"
        } catch DiscoveryError.tailnetClientMissing {
            return "Client not installed"
        } catch {
            return "Check that Tailscale is connected"
        }
    }

    static func ping(host: String) async -> Bool {
        guard !Task.isCancelled, let address = DesktopDiscovery.normalizedAddress(host) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: IPv6Address(address) == nil ? "/sbin/ping" : "/sbin/ping6")
        process.arguments = ["-n", "-c", "1", address]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let (results, response) = AsyncStream<Bool>.makeStream()
        process.terminationHandler = { child in
            response.yield(child.terminationStatus == 0)
            response.finish()
        }
        do { try process.run() } catch { return false }
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            response.finish()
        }
        defer {
            timeout.cancel()
            if process.isRunning { process.terminate() }
        }
        for await reply in results { return reply }
        return false
    }

    static func tcp(host: String, port: UInt16) async -> TCP {
        guard !Task.isCancelled else { return .cancelled }
        guard port > 0, let endpoint = NWEndpoint.Port(rawValue: port) else { return .unreachable }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpoint, using: .tcp)
        let (results, response) = AsyncStream<TCP>.makeStream(bufferingPolicy: .bufferingOldest(1))
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: response.yield(.open)
            case let .waiting(error), let .failed(error):
                switch error {
                case .posix(.ECONNREFUSED): response.yield(.refused)
                case .posix(.ETIMEDOUT): response.yield(.timedOut)
                case .dns: response.yield(.dnsFailure)
                default: response.yield(.unreachable)
                }
            case .cancelled: response.finish()
            default: break
            }
        }
        connection.start(queue: .global(qos: .utility))
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            response.yield(.timedOut)
        }
        defer {
            timeout.cancel()
            connection.cancel()
            response.finish()
        }
        for await status in results { return status }
        return .cancelled
    }
}
