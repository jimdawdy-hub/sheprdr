#if canImport(CSheprdrRDP)
import Foundation
import Security

enum RDPCredentials {
    private static let service = "org.sheprdr.rdp"

    static func password(for tile: WorkspaceConfig.Tile, username: String) -> String? {
        guard var query = identity(tile, username: username) else { return nil }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for tile: WorkspaceConfig.Tile, username: String) -> OSStatus {
        guard let query = identity(tile, username: username) else { return errSecParam }
        let value = [kSecValueData as String: Data(password.utf8)]
        var item = query
        item[kSecValueData as String] = value[kSecValueData as String]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, value as CFDictionary)
        }
        return status
    }

    static func identity(_ tile: WorkspaceConfig.Tile, username: String) -> [String: Any]? {
        guard let pin = tile.normalizedCertificateSHA256 else { return nil }
        // The prefix keeps legacy host:port/user accounts separate even for usernames containing a slash.
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(pin)/\(tile.host ?? ""):\(tile.port ?? 3389)/\(username)",
        ]
    }
}
#endif
