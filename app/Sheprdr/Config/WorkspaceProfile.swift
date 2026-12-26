import Foundation

/// Editable connection settings. Credentials are handled separately by Keychain.
struct WorkspaceProfile {
    static let defaultUploadDirectory = "~/Downloads"

    let id: String
    let original: WorkspaceConfig.Tile?
    var label: String
    var host: String
    var kind: WorkspaceConfig.Kind
    var port = 3389
    var width: Int
    var height: Int
    var fps = 30
    var app = "Desktop"
    var username = ""
    var certificateSHA256 = ""
    var sshTarget = ""
    var telemetry = false
    var uploadDirectory = defaultUploadDirectory
    var wakeMAC = ""
    var clipboardSession = ""
    var sessionType: String?
    var dynamicResolution: Bool?
    var autoReconnect: Bool?

    init(host: String = "", kind: WorkspaceConfig.Kind = .rdp) {
        id = UUID().uuidString.lowercased()
        original = nil
        self.host = host
        label = host
        self.kind = kind
        width = kind == .moonlight ? 1920 : 1280
        height = kind == .moonlight ? 1080 : 800
    }

    init(tile: WorkspaceConfig.Tile) {
        id = tile.id
        original = tile
        label = tile.label
        host = tile.host ?? ""
        kind = tile.kind
        port = tile.port ?? 3389
        width = tile.width ?? 1280
        height = tile.height ?? 800
        app = tile.app ?? "Desktop"
        fps = tile.fps ?? 30
        username = tile.username ?? ""
        certificateSHA256 = tile.certificateSHA256 ?? ""
        sshTarget = tile.sshTarget ?? ""
        telemetry = tile.telemetry ?? false
        uploadDirectory = tile.uploadDirectory ?? Self.defaultUploadDirectory
        wakeMAC = tile.wakeMAC ?? ""
        clipboardSession = tile.clipboardSession ?? ""
        sessionType = tile.sessionType
        dynamicResolution = tile.dynamicResolution
        autoReconnect = tile.autoReconnect
    }

    /// Only fields owned by the editor. The source document retains other keys and comments.
    var fields: [String: String] {
        var result = [
            "id": tomlString(id), "label": tomlString(label), "kind": tomlString(kind.rawValue),
            "host": tomlString(host), "width": String(width), "height": String(height),
        ]
        var optional = ["ssh_target": sshTarget, "clipboard_session": clipboardSession,
                        "session_type": sessionType ?? "", "wake_mac": wakeMAC]
        if telemetry || original?.telemetry != nil { result["telemetry"] = String(telemetry) }
        if uploadDirectory != Self.defaultUploadDirectory || original?.uploadDirectory != nil {
            optional["upload_directory"] = uploadDirectory
        }
        result["auto_reconnect"] = autoReconnect.map(String.init)
        if kind == .rdp {
            result["dynamic_resolution"] = dynamicResolution.map(String.init)
            result["port"] = String(port)
            optional["username"] = username
            optional["certificate_sha256"] = certificateSHA256
        } else if kind == .moonlight {
            result["app"] = tomlString(app)
            result["codec"] = tomlString("h264")
            result["fps"] = String(fps)
        }
        for (key, value) in optional where !value.isEmpty { result[key] = tomlString(value) }
        return result
    }
}

/// TOML basic string, using its defined escape for each ASCII control character.
func tomlString(_ value: String) -> String {
    var result = "\""
    for scalar in value.unicodeScalars {
        switch scalar {
        case "\"": result += "\\\""
        case "\\": result += "\\\\"
        case "\n": result += "\\n"
        case "\r": result += "\\r"
        case "\t": result += "\\t"
        case _ where scalar.value < 0x20 || scalar.value == 0x7F:
            result += String(format: "\\u%04X", scalar.value)
        default: result.unicodeScalars.append(scalar)
        }
    }
    return result + "\""
}
