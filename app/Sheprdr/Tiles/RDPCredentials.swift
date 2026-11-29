#if canImport(CSheprdrRDP)
import Foundation
import Security

enum RDPCredentials {
    private static let service = "org.sheprdr.rdp"

    static func password(for tile: WorkspaceConfig.Tile, username: String) -> String? {
        var query = identity(tile, username: username)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for tile: WorkspaceConfig.Tile, username: String) -> OSStatus {
        let query = identity(tile, username: username)
        let value = [kSecValueData as String: Data(password.utf8)]
        var item = query
        item[kSecValueData as String] = value[kSecValueData as String]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, value as CFDictionary)
        }
        return status
    }

    private static func identity(_ tile: WorkspaceConfig.Tile, username: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(tile.host ?? ""):\(tile.port ?? 3389)/\(username)",
        ]
    }
}
#endif
