#if canImport(CSheprdrMoonlight)
import CFNetwork
import CSheprdrMoonlight
import Foundation
import Security

struct SunshinePairing: Codable {
    let serverID: String
    let certificate: Data
    let httpsPort: UInt16
    let client: SunshineClientIdentity

    static func load(host: String) throws -> SunshinePairing? {
        var query = keychainIdentity(host: host)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &item)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = item as? Data,
              let pairing = try? JSONDecoder().decode(Self.self, from: data) else {
            throw SunshineControlError.identityUnavailable
        }
        return pairing
    }

    func save(host: String) throws {
        let query = Self.keychainIdentity(host: host)
        let data = try JSONEncoder().encode(self)
        var inserted = query
        inserted[kSecValueData as String] = data
        var result = SecItemAdd(inserted as CFDictionary, nil)
        if result == errSecDuplicateItem {
            result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard result == errSecSuccess else { throw SunshineControlError.identityUnavailable }
    }

    private static func keychainIdentity(host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.sheprdr.sunshine",
            kSecAttrAccount as String: host.lowercased(),
        ]
    }
}

struct SunshinePreparedStream {
    let server: SunshineServerInfo
    let url: String
    let key: Data
    let iv: Data
}

enum SunshineClient {
    static func pair(host: String, pin: String) async throws -> SunshinePairing {
        guard pin.utf8.count == 4, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw SunshineControlError.invalidPin
        }
        let identity = try SunshineClientIdentity.create()
        let tlsIdentity = try identity.tlsIdentity()
        let initial = SunshineHTTP(host: host, port: 47989, clientID: identity.id, credential: nil, pairing: true)
        let discovery = try SunshineServerInfo(await initial.request("serverinfo"))
        let salt = try SunshineCrypto.random(16)
        let key = Data(SunshineCrypto.digest(salt + Data(pin.utf8)).prefix(16))
        let certificateReply = try await pairedReply(initial, arguments: [
            URLQueryItem(name: "phrase", value: "getservercert"),
            URLQueryItem(name: "salt", value: salt.hexString),
            URLQueryItem(name: "clientcert", value: identity.certificatePEM.hexString),
        ], timeout: 120)
        let serverDER = try SunshineCrypto.certificateDER(Data(sunshineHex: certificateReply.value("plaincert")))

        let clientChallenge = try SunshineCrypto.random(16)
        let challengeReply = try await pairedReply(initial, arguments: [
            URLQueryItem(name: "clientchallenge", value: SunshineCrypto.aes(clientChallenge, key: key, encrypt: true).hexString),
        ])
        let response = try SunshineCrypto.aes(Data(sunshineHex: challengeReply.value("challengeresponse")), key: key, encrypt: false)
        guard response.count >= 48 else { throw SunshineControlError.invalidPin }

        let clientSecret = try SunshineCrypto.random(16)
        let clientDER = try SunshineCrypto.certificateDER(identity.certificatePEM)
        let clientSignature = try SunshineCrypto.certificateSignature(clientDER)
        let clientProof = SunshineCrypto.digest(Data(response[32..<48]) + clientSignature + clientSecret)
        let proofReply = try await pairedReply(initial, arguments: [
            URLQueryItem(name: "serverchallengeresp", value: SunshineCrypto.aes(clientProof, key: key, encrypt: true).hexString),
        ])
        let serverProof = try Data(sunshineHex: proofReply.value("pairingsecret"))
        let serverSecret = Data(serverProof.prefix(16))
        let signature = Data(serverProof.dropFirst(16))
        guard serverProof.count > 16, SunshineCrypto.verify(signature, message: serverSecret, certificate: serverDER) else {
            throw SunshineControlError.changedIdentity
        }
        let serverSignature = try SunshineCrypto.certificateSignature(serverDER)
        guard SunshineCrypto.digest(clientChallenge + serverSignature + serverSecret) == response.prefix(32) else {
            throw SunshineControlError.invalidPin
        }

        let finalProof = clientSecret + (try identity.sign(clientSecret))
        _ = try await pairedReply(initial, arguments: [
            URLQueryItem(name: "clientpairingsecret", value: finalProof.hexString),
        ])
        let tls = SunshineHTTP(
            host: host, port: discovery.httpsPort, clientID: identity.id,
            credential: .init(certificate: serverDER, identity: tlsIdentity), pairing: true
        )
        _ = try await pairedReply(tls, arguments: [URLQueryItem(name: "phrase", value: "pairchallenge")])
        let verified = try SunshineServerInfo(await tls.request("serverinfo"))
        guard verified.id == discovery.id else { throw SunshineControlError.changedIdentity }
        guard verified.paired else { throw SunshineControlError.notPaired }
        return SunshinePairing(serverID: verified.id, certificate: serverDER, httpsPort: discovery.httpsPort, client: identity)
    }

    static func test(host: String, app: String, pairing: SunshinePairing) async throws {
        let (_, _, applications) = try await pairedApplications(host: host, pairing: pairing)
        _ = try SunshineServerInfo.applicationID(named: app, list: applications)
    }

    private static func pairedApplications(host: String, pairing: SunshinePairing) async throws
        -> (SunshineHTTP, SunshineServerInfo, Data) {
        let client = SunshineHTTP(
            host: host, port: pairing.httpsPort, clientID: pairing.client.id,
            credential: .init(certificate: pairing.certificate, identity: try pairing.client.tlsIdentity()), pairing: false
        )
        let server = try SunshineServerInfo(await client.request("serverinfo"))
        guard server.id == pairing.serverID else { throw SunshineControlError.changedIdentity }
        guard server.paired else { throw SunshineControlError.notPaired }
        let applications = try await client.request("applist")
        return (client, server, applications)
    }

    static func prepare(tile: WorkspaceConfig.Tile, pairing: SunshinePairing) async throws -> SunshinePreparedStream {
        guard let host = tile.host, let app = tile.app, let width = tile.width,
              let height = tile.height, let fps = tile.fps else { throw SunshineControlError.invalidResponse }
        let (client, server, applications) = try await pairedApplications(host: host, pairing: pairing)
        let action = try server.streamAction(appNamed: app, list: applications, expectedHost: pairing.serverID)
        let key = try SunshineCrypto.random(16)
        let firstIVBytes = try SunshineCrypto.random(4)
        let keyID = firstIVBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        var arguments = [
            URLQueryItem(name: "appid", value: String(action.appID)),
            URLQueryItem(name: "mode", value: "\(width)x\(height)x\(fps)"),
            URLQueryItem(name: "additionalStates", value: "1"),
            URLQueryItem(name: "sops", value: "0"),
            URLQueryItem(name: "rikey", value: key.hexString),
            URLQueryItem(name: "rikeyid", value: String(Int32(bitPattern: keyID))),
            URLQueryItem(name: "localAudioPlayMode", value: "0"),
            URLQueryItem(name: "surroundAudioInfo", value: "196610"),
            URLQueryItem(name: "remoteControllersBitmap", value: "0"),
            URLQueryItem(name: "gcmap", value: "0"),
            URLQueryItem(name: "gcpersist", value: "0"),
        ]
        if let raw = sheprdr_moonlight_launch_parameters() {
            var options = URLComponents()
            options.percentEncodedQuery = String(String(cString: raw).drop(while: { $0 == "&" }))
            arguments += options.queryItems ?? []
        }
        let now = try SunshineServerInfo(await client.request("serverinfo"))
        guard try now.streamAction(appNamed: app, list: applications, expectedHost: pairing.serverID) == action else {
            throw SunshineControlError.otherAppActive
        }
        let launch = try SunshineReply(await client.request(action.endpoint, arguments: arguments, timeout: 20))
        let url = try streamURL(launch.value("sessionUrl0"), host: host)
        return SunshinePreparedStream(server: now, url: url, key: key, iv: firstIVBytes + Data(count: 12))
    }

    private static func pairedReply(_ http: SunshineHTTP, arguments: [URLQueryItem], timeout: TimeInterval = 5) async throws -> SunshineReply {
        let response = try SunshineReply(await http.request("pair", arguments: [
            URLQueryItem(name: "devicename", value: "Sheprdr"),
            URLQueryItem(name: "updateState", value: "1"),
        ] + arguments, timeout: timeout))
        guard try response.value("paired") == "1" else { throw SunshineControlError.invalidPin }
        return response
    }

    private static func streamURL(_ supplied: String, host: String) throws -> String {
        guard var parts = URLComponents(string: supplied), let scheme = parts.scheme, ["rtsp", "rtspenc"].contains(scheme),
              parts.host != nil, let port = parts.port, (1...65_535).contains(port),
              parts.user == nil, parts.password == nil, parts.fragment == nil else {
            throw SunshineControlError.invalidResponse
        }
        parts.host = DesktopDiscovery.urlHost(host)
        guard let bound = parts.string else { throw SunshineControlError.invalidResponse }
        return bound
    }
}

private final class SunshineHTTP {
    private let host: String
    private let port: UInt16
    private let clientID: String
    private let authenticated: Bool
    private let pairing: Bool
    private let session: URLSession
    private let trust: SunshineConnectionTrust

    init(host: String, port: UInt16, clientID: String, credential: SunshineConnectionTrust.Credential?, pairing: Bool) {
        self.host = host
        self.port = port
        self.clientID = clientID
        self.pairing = pairing
        authenticated = credential != nil
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        trust = SunshineConnectionTrust(host: host, port: port, credential: credential)
        session = URLSession(
            configuration: config, delegate: trust, delegateQueue: nil
        )
    }

    deinit { session.invalidateAndCancel() }

    func request(_ endpoint: String, arguments: [URLQueryItem] = [], timeout: TimeInterval = 5) async throws -> Data {
        try Task.checkCancellation()
        var parts = URLComponents()
        parts.scheme = authenticated ? "https" : "http"
        parts.host = DesktopDiscovery.urlHost(host)
        parts.port = Int(port)
        parts.path = "/" + endpoint
        parts.queryItems = [
            URLQueryItem(name: "uniqueid", value: clientID),
            URLQueryItem(name: "uuid", value: UUID().uuidString),
        ] + arguments
        guard let url = parts.url else { throw SunshineControlError.invalidResponse }
        let request = URLRequest(url: url, timeoutInterval: timeout)
        do {
            // AsyncBytes needs the explicit delegate for TLS challenges on macOS 14.
            let (stream, response) = try await session.bytes(for: request, delegate: trust)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= 256 * 1024 else { throw SunshineControlError.invalidResponse }
            var bytes = Data()
            for try await byte in stream {
                guard bytes.count < 256 * 1024 else { throw SunshineControlError.invalidResponse }
                bytes.append(byte)
            }
            return bytes
        } catch let error as SunshineControlError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw trust.failure(error, pairing: pairing)
        }
    }
}

final class SunshineConnectionTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    struct Credential {
        let certificate: Data
        let identity: SunshineTLSIdentity
    }

    private let host: String
    private let port: UInt16
    private let credential: Credential?
    private let lock = NSLock()
    private var challengeRejected = false

    init(host: String, port: UInt16, credential: Credential?) {
        self.host = host
        self.port = port
        self.credential = credential
    }

    func failure(_ error: Error, pairing: Bool) -> SunshineControlError {
        // URLSession can surface a cancelled authentication challenge as a lost connection.
        guard !pairing, !lock.withLock({ challengeRejected }), error is URLError else { return .connectionUnavailable }
        var cause = error
        // Fail closed if a malformed NSError chain is cyclic or unusually deep.
        for _ in 0..<8 {
            let ns = cause as NSError
            guard ns.userInfo[NSURLErrorFailingURLPeerTrustErrorKey] == nil,
                  Self.isNetworkFailure(ns) else { return .connectionUnavailable }
            guard let underlying = ns.userInfo[NSUnderlyingErrorKey] else { return .networkUnavailable }
            guard let next = underlying as? Error else { return .connectionUnavailable }
            cause = next
        }
        return .connectionUnavailable
    }

    private static func isNetworkFailure(_ error: NSError) -> Bool {
        if error.domain == NSPOSIXErrorDomain {
            guard let code = Int32(exactly: error.code) else { return false }
            switch code {
            case ECONNRESET, ECONNABORTED, ECONNREFUSED, EHOSTDOWN, EHOSTUNREACH,
                 ENETDOWN, ENETUNREACH, ENETRESET, ENOTCONN, EPIPE, ETIMEDOUT:
                return true
            default: return false
            }
        }
        // CFNetwork wraps URL errors in its own domain, including TLS and authentication failures.
        if error.domain == kCFErrorDomainCFNetwork as String {
            if error.code == CFNetworkErrors.cfHostErrorHostNotFound.rawValue ||
                error.code == CFNetworkErrors.cfErrorHTTPConnectionLost.rawValue { return true }
        } else if error.domain != NSURLErrorDomain { return false }
        switch URLError.Code(rawValue: error.code) {
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
             .notConnectedToInternet, .networkConnectionLost, .timedOut:
            return true
        default: return false
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        resolve(challenge.protectionSpace, previousFailures: challenge.previousFailureCount)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        resolve(challenge.protectionSpace, previousFailures: challenge.previousFailureCount)
    }

    func resolve(_ space: URLProtectionSpace, previousFailures: Int) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard previousFailures == 0, let credential = matchingCredential(space) else {
            lock.withLock { challengeRejected = true }
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, credential)
    }

    private func matchingCredential(_ space: URLProtectionSpace) -> URLCredential? {
        guard let credential, let challengeHost = DesktopDiscovery.normalizedAddress(space.host),
              let expectedHost = DesktopDiscovery.normalizedAddress(host),
              challengeHost.caseInsensitiveCompare(expectedHost) == .orderedSame, space.port == Int(port) else {
            return nil
        }
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust,
                  let leaves = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = leaves.first,
                  SecCertificateCopyData(leaf) as Data == credential.certificate else {
                return nil
            }
            return URLCredential(trust: trust)
        case NSURLAuthenticationMethodClientCertificate:
            return URLCredential(identity: credential.identity.value, certificates: nil, persistence: .forSession)
        default:
            return nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
#endif
