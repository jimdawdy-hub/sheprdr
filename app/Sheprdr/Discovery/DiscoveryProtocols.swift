import Foundation
import Network

final class DiscoveryRDPProbe: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "org.sheprdr.discovery.rdp")
    private var continuation: CheckedContinuation<Bool?, Never>?
    private var cancelled = false

    // TPKT and X.224 Connection Request followed by RDP_NEG_REQ for TLS and CredSSP.
    // https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpbcgr/902b090b-9cb3-4efc-92bf-ee13373371e3
    private static let request = Data([
        3, 0, 0, 19, 14, 0xe0, 0, 0, 0, 0, 0,
        1, 0, 8, 0, 3, 0, 0, 0,
    ])

    init(host: String, port: UInt16) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    func verify(timeout: TimeInterval) async -> Bool? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !self.cancelled else { continuation.resume(returning: nil); return }
                    self.continuation = continuation
                    self.connection.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .ready: self?.send()
                        case .failed, .waiting, .cancelled: self?.finish(nil)
                        default: break
                        }
                    }
                    self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(nil) }
                    self.connection.start(queue: self.queue)
                }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.finish(nil)
            }
        }
    }

    private func send() {
        connection.send(content: Self.request, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            guard error == nil else { self.finish(nil); return }
            self.connection.receive(minimumIncompleteLength: 19, maximumLength: 19) { [weak self] data, _, _, error in
                self?.finish(error == nil ? data.flatMap(Self.acceptedSecurity) : nil)
            }
        })
    }

    private func finish(_ matched: Bool?) {
        guard let continuation else { return }
        self.continuation = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(returning: matched)
    }

    private static func acceptedSecurity(_ data: Data) -> Bool? {
        let bytes = [UInt8](data)
        guard bytes.count == 19, bytes.prefix(8).elementsEqual([3, 0, 0, 19, 14, 0xd0, 0, 0]),
              bytes[10] == 0, bytes[13] == 8, bytes[14] == 0, bytes.suffix(3).allSatisfy({ $0 == 0 }) else {
            return nil
        }
        switch bytes[11] {
        case 2 where bytes[15] == 1 || bytes[15] == 2: return true
        case 2 where bytes[15] == 0: return false
        case 3 where bytes[12] == 0 && (1...7).contains(bytes[15]): return false
        default: return nil
        }
    }
}

enum DiscoverySunshineProbe {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 3
        config.connectionProxyDictionary = [
            "HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false,
            "ProxyAutoConfigEnable": false, "ProxyAutoDiscoveryEnable": false,
        ]
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func verify(host: String, port: UInt16, timeout: TimeInterval) async -> Bool {
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = DesktopDiscovery.urlHost(host)
        parts.port = Int(port)
        parts.path = "/serverinfo"
        parts.queryItems = [URLQueryItem(name: "uuid", value: UUID().uuidString)]
        guard let url = parts.url else { return false }
        do {
            let (stream, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: timeout))
            let limit = 256 * 1024
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= limit else { return false }
            var bytes = Data()
            for try await byte in stream {
                guard bytes.count < limit else { return false }
                bytes.append(byte)
            }
            return try SunshineServerInfo(bytes).isSunshine
        } catch {
            return false
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }
}
