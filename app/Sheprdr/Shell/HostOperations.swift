import Foundation

struct HostOperations {
    static func isUploadDirectory(_ value: String) -> Bool {
        guard value.utf8.count < 4096,
              value.range(of: #"\A~?/(?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+/?\z"#,
                          options: .regularExpression) != nil else { return false }
        return !value.split(separator: "/").contains { $0 == "." || $0 == ".." }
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
}
