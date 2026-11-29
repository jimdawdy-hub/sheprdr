#if canImport(CSheprdrMoonlight)
import CSheprdrMoonlight
import CryptoKit
import Foundation
import Security

struct SunshineTLSIdentity {
    let value: SecIdentity
    // Keep the backing Keychain available through the URLSession handshake.
    fileprivate let temporaryKeychain: SunshineTemporaryKeychain?
}

private final class SunshineTemporaryKeychain {
    let value: SecKeychain
    private let directory: URL

    init() throws {
        var password = try SunshineCrypto.random(32)
        defer { password.resetBytes(in: 0..<password.count) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sheprdr-sunshine-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw SunshineControlError.identityUnavailable
        }
        var keychain: SecKeychain?
        let path = directory.appendingPathComponent("identity.keychain").path
        let status = path.withCString { path in
            password.withUnsafeBytes { bytes in
                SecKeychainCreate(path, UInt32(bytes.count), bytes.baseAddress, false, nil, &keychain)
            }
        }
        guard status == errSecSuccess, let keychain else {
            try? FileManager.default.removeItem(at: directory)
            throw SunshineControlError.identityUnavailable
        }
        self.value = keychain
        self.directory = directory
    }

    deinit {
        SecKeychainDelete(value)
        try? FileManager.default.removeItem(at: directory)
    }
}

struct SunshineClientIdentity: Codable {
    let id: String
    let password: String
    let pkcs12: Data
    let certificatePEM: Data

    static func create() throws -> SunshineClientIdentity {
        let id = try SunshineCrypto.random(8).hexString
        let password = try SunshineCrypto.random(24).hexString
        var key = SheprdrBytes()
        var certificate = SheprdrBytes()
        defer {
            sheprdr_sunshine_bytes_free(&key)
            sheprdr_sunshine_bytes_free(&certificate)
        }
        guard password.withCString({ sheprdr_sunshine_identity($0, &key, &certificate) }),
              let keyData = key.data, let certificateData = certificate.data else {
            throw SunshineControlError.identityUnavailable
        }
        return SunshineClientIdentity(
            id: id, password: password, pkcs12: Data(bytes: keyData, count: key.length),
            certificatePEM: Data(bytes: certificateData, count: certificate.length)
        )
    }

    func tlsIdentity() throws -> SunshineTLSIdentity {
        if #available(macOS 15.0, *) {
            let identity = try importPKCS12(pkcs12 as CFData, destination: (kSecImportToMemoryOnly, true))
            return SunshineTLSIdentity(value: identity, temporaryKeychain: nil)
        }
        return try macOS14TLSIdentity()
    }

    private func importPKCS12(_ payload: CFData, destination: (CFString, Any)) throws -> SecIdentity {
        let options = [kSecImportExportPassphrase as String: password, destination.0 as String: destination.1]
        var items: CFArray?
        guard SecPKCS12Import(payload, options as CFDictionary, &items) == errSecSuccess,
              let dictionaries = items as? [[String: Any]],
              let value = dictionaries.first?[kSecImportItemIdentity as String],
              CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
            throw SunshineControlError.identityUnavailable
        }
        return value as! SecIdentity
    }

    private func macOS14TLSIdentity() throws -> SunshineTLSIdentity {
        // macOS 14 requires the compatibility export and an explicit temporary
        // Keychain destination. The stored PKCS#12 keeps its modern encoding.
        var compatible = SheprdrBytes()
        defer { sheprdr_sunshine_bytes_free(&compatible) }
        let exported = pkcs12.withBytes { bytes, length in
            password.withCString { sheprdr_sunshine_macos14_pkcs12(bytes, length, $0, &compatible) }
        }
        guard exported, let bytes = compatible.data,
              let payload = CFDataCreateWithBytesNoCopy(nil, bytes, compatible.length, kCFAllocatorNull) else {
            throw SunshineControlError.identityUnavailable
        }
        let keychain = try SunshineTemporaryKeychain()
        let identity = try importPKCS12(payload, destination: (kSecImportExportKeychain, keychain.value))
        return SunshineTLSIdentity(value: identity, temporaryKeychain: keychain)
    }

    func sign(_ challenge: Data) throws -> Data {
        try SunshineCrypto.blob { output in
            pkcs12.withBytes { key, size in
                password.withCString { password in
                    challenge.withBytes { data, count in
                        sheprdr_sunshine_sign(key, size, password, data, count, output)
                    }
                }
            }
        }
    }
}

enum SunshineCrypto {
    static func random(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { bytes in
            guard let address = bytes.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, address)
        }
        guard status == errSecSuccess else { throw SunshineControlError.identityUnavailable }
        return data
    }

    static func certificateDER(_ pem: Data) throws -> Data {
        try blob { output in pem.withBytes { sheprdr_sunshine_der($0, $1, output) } }
    }

    static func certificateSignature(_ der: Data) throws -> Data {
        try blob { output in der.withBytes { sheprdr_sunshine_certificate_signature($0, $1, output) } }
    }

    static func verify(_ proof: Data, message: Data, certificate: Data) -> Bool {
        certificate.withBytes { der, derLength in
            message.withBytes { bytes, length in
                proof.withBytes { proof, proofLength in
                    sheprdr_sunshine_verify(der, derLength, bytes, length, proof, proofLength)
                }
            }
        }
    }

    static func aes(_ input: Data, key: Data, encrypt: Bool) throws -> Data {
        guard key.count == 16 else { throw SunshineControlError.invalidResponse }
        var result = Data(count: input.count)
        let success = key.withBytes { key, _ in
            input.withBytes { bytes, length in
                result.withUnsafeMutableBytes { output in
                    sheprdr_sunshine_aes128(key, bytes, length, output.bindMemory(to: UInt8.self).baseAddress, encrypt)
                }
            }
        }
        guard success else { throw SunshineControlError.invalidResponse }
        return result
    }

    static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func blob(_ operation: (UnsafeMutablePointer<SheprdrBytes>) -> Bool) throws -> Data {
        var output = SheprdrBytes()
        defer { sheprdr_sunshine_bytes_free(&output) }
        guard operation(&output), let bytes = output.data else { throw SunshineControlError.invalidResponse }
        return Data(bytes: bytes, count: output.length)
    }
}

extension Data {
    fileprivate func withBytes<Result>(_ operation: (UnsafePointer<UInt8>?, Int) -> Result) -> Result {
        withUnsafeBytes { bytes in operation(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count) }
    }

    var hexString: String { self.map { String(format: "%02x", $0) }.joined() }

    init(sunshineHex text: String) throws {
        guard text.utf8.count <= 128 * 1024, !text.isEmpty, text.utf8.count.isMultiple(of: 2) else {
            throw SunshineControlError.invalidResponse
        }
        self.init()
        reserveCapacity(text.utf8.count / 2)
        var high: UInt8?
        for byte in text.utf8 {
            let value: UInt8
            switch byte {
            case 48...57: value = byte - 48
            case 65...70: value = byte - 55
            case 97...102: value = byte - 87
            default: throw SunshineControlError.invalidResponse
            }
            if let nibble = high {
                append((nibble << 4) | value)
                high = nil
            } else {
                high = value
            }
        }
    }
}
#endif
