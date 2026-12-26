#if canImport(CSheprdrMoonlight)
import Foundation
import Testing
@testable import SheprdrCompanion

struct SunshineNetworkTests {
    @Test func networkWrappersDoNotHideCancellationOrSecurityFailures() {
        let trust = SunshineConnectionTrust(host: "desktop.invalid", port: 47984, credential: nil)
        let causes: [Error] = [
            CancellationError(), SunshineControlError.changedIdentity, SunshineControlError.notPaired,
            NSError(domain: NSOSStatusErrorDomain, code: -9807),
            URLError(.timedOut, userInfo: [NSUnderlyingErrorKey: URLError(.serverCertificateUntrusted)])
        ]
        for cause in causes {
            let wrapped = URLError(.networkConnectionLost, userInfo: [NSUnderlyingErrorKey: cause])
            #expect(trust.failure(wrapped, pairing: false) == .connectionUnavailable)
        }
        let marked = URLError(.timedOut, userInfo: [NSURLErrorFailingURLPeerTrustErrorKey: true])
        #expect(trust.failure(marked, pairing: false) == .connectionUnavailable)
        let reset = NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET))
        let lost = URLError(.networkConnectionLost, userInfo: [NSUnderlyingErrorKey: reset])
        #expect(trust.failure(lost, pairing: false) == .networkUnavailable)
    }

    @Test func rejectedAuthenticationOverridesSubsequentTransportErrors() {
        let trust = SunshineConnectionTrust(host: "desktop.invalid", port: 47984, credential: nil)
        let space = URLProtectionSpace(host: "desktop.invalid", port: 47984, protocol: "https", realm: nil,
                                       authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        #expect(trust.resolve(space, previousFailures: 0).0 == .cancelAuthenticationChallenge)
        for code in [URLError.Code.networkConnectionLost, .timedOut, .cannotConnectToHost] {
            #expect(trust.failure(URLError(code), pairing: false) == .connectionUnavailable)
        }
        let fresh = SunshineConnectionTrust(host: "desktop.invalid", port: 47984, credential: nil)
        #expect(fresh.failure(URLError(.networkConnectionLost), pairing: false) == .networkUnavailable)
        for cause in [URLError.Code.userAuthenticationRequired, .clientCertificateRejected, .secureConnectionFailed, .cancelled] {
            let wrapped = URLError(.networkConnectionLost, userInfo: [NSUnderlyingErrorKey: URLError(cause)])
            #expect(fresh.failure(wrapped, pairing: false) == .connectionUnavailable)
        }
    }

    @Test func onlyHostAndNetworkFailuresAreRetryableDuringStreaming() {
        let trust = SunshineConnectionTrust(host: "desktop.invalid", port: 47984, credential: nil)
        let transient: [URLError.Code] = [
            .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
            .notConnectedToInternet, .networkConnectionLost, .timedOut
        ]
        for code in transient {
            #expect(trust.failure(URLError(code), pairing: false) == .networkUnavailable)
            #expect(trust.failure(URLError(code), pairing: true) == .connectionUnavailable)
        }
        let blocked: [URLError.Code] = [
            .cancelled, .badServerResponse, .cannotParseResponse, .badURL, .resourceUnavailable,
            .userAuthenticationRequired, .userCancelledAuthentication, .secureConnectionFailed,
            .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot, .clientCertificateRequired, .clientCertificateRejected
        ]
        for code in blocked {
            #expect(trust.failure(URLError(code), pairing: false) == .connectionUnavailable)
        }
        #expect(trust.failure(CancellationError(), pairing: false) == .connectionUnavailable)
        #expect(trust.failure(NSError(domain: NSPOSIXErrorDomain, code: URLError.timedOut.rawValue),
                              pairing: false) == .connectionUnavailable)
        #expect(SunshineControlError.networkUnavailable.localizedDescription.contains("Sunshine"))
    }
}
#endif
