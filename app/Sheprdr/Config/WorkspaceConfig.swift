import Foundation
import TOMLDecoder

/// The workspace described by one `config.toml`.
struct WorkspaceConfig: Decodable {
    private struct InvalidSetting: LocalizedError {
        let field: String
        let detail: String

        init(_ field: String, _ detail: String) {
            self.field = field
            self.detail = detail
        }

        var errorDescription: String? { "\(field) \(detail)" }
    }

    struct Hotkey: Decodable, Equatable {
        let modifiers: Set<String>
        let key: String

        var displayString: String {
            (["ctrl", "opt", "shift", "cmd"].filter(modifiers.contains) + [key]).joined(separator: "+")
        }

        private static let modifierNames = [
            "cmd": "cmd", "command": "cmd", "ctrl": "ctrl", "control": "ctrl",
            "shift": "shift", "alt": "opt", "opt": "opt", "option": "opt",
        ]
        private static let namedKeys: Set<String> = [
            "enter", "escape", "space", "tab", "left", "right", "up", "down", "backspace", "delete",
        ]

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            try self.init(raw, field: decoder.codingPath.map(\.stringValue).joined(separator: "."))
        }

        init(_ raw: String, field: String) throws {
            let parts = raw.lowercased().components(separatedBy: "+").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let modifiers = Set(parts.dropLast().compactMap { Self.modifierNames[$0] })
            let lastPart = parts.last ?? ""
            let key = lastPart == "return" ? "enter" : lastPart
            guard !modifiers.isEmpty, modifiers.count == parts.count - 1,
                  Self.namedKeys.contains(key) || WorkspaceConfig.matches(key, "[a-z0-9]") else {
                throw InvalidSetting(field, "must contain distinct modifiers and a key.")
            }
            self.modifiers = modifiers
            self.key = key
        }
    }

    struct Window: Decodable {
        let zoomHotkey: Hotkey
        let macHotkey: Hotkey
        private let useNumberShortcuts: Bool?
        let autoReconnect: Bool?
        let followFocusAudio: Bool?
        var numberShortcuts: Bool { useNumberShortcuts ?? true }

        var keybindings: [String: String] {
            var fields = ["zoom_hotkey": tomlString(zoomHotkey.displayString),
                          "mac_hotkey": tomlString(macHotkey.displayString)]
            fields["number_shortcuts"] = useNumberShortcuts.map(String.init)
            return fields
        }

        enum CodingKeys: String, CodingKey {
            case zoomHotkey = "zoom_hotkey"
            case macHotkey = "mac_hotkey"
            case useNumberShortcuts = "number_shortcuts"
            case autoReconnect = "auto_reconnect"
            case followFocusAudio = "follow_focus_audio"
        }
    }

    struct Clipboard: Decodable {
        let mode: String
        let maxBytes: Int

        enum CodingKeys: String, CodingKey {
            case mode
            case maxBytes = "max_bytes"
        }
    }

    enum Kind: String, Decodable {
        case macAnchor = "mac_anchor"
        case rdp
        case moonlight
    }

    struct Tile: Decodable, Equatable {
        let id: String
        let label: String
        let kind: Kind
        let windowTitle: String?
        let host: String?
        let port: Int?
        let width: Int?
        let height: Int?
        let app: String?
        let codec: String?
        let fps: Int?
        let sshTarget: String?
        let telemetry: Bool?
        let uploadDirectory: String?
        let wakeMAC: String?
        let clipboardSession: String?
        let username: String?
        let certificateSHA256: String?

        let sessionType: String?
        let autoReconnect: Bool?
        let dynamicResolution: Bool?

        var effectiveSessionType: String { sessionType ?? (kind == .rdp ? "x11" : "wayland") }

        var normalizedCertificateSHA256: String? {
            certificateSHA256?.replacingOccurrences(of: ":", with: "").lowercased()
        }

        func hasSameRDPLogin(as other: Self) -> Bool {
            kind == .rdp && other.kind == .rdp && id == other.id && host == other.host &&
                port == other.port && username == other.username && normalizedCertificateSHA256 == other.normalizedCertificateSHA256
        }

        enum CodingKeys: String, CodingKey {
            case id, label, kind, host, port, width, height, app, codec, fps, username
            case sessionType = "session_type"
            case autoReconnect = "auto_reconnect"
            case dynamicResolution = "dynamic_resolution"
            case windowTitle = "window_title"
            case sshTarget = "ssh_target"
            case telemetry
            case uploadDirectory = "upload_directory"
            case wakeMAC = "wake_mac"
            case clipboardSession = "clipboard_session"
            case certificateSHA256 = "certificate_sha256"
        }

        fileprivate func validate() throws {
            let prefix = "tiles[\(id)]"
            guard WorkspaceConfig.hasText(label) else {
                throw InvalidSetting("\(prefix).label", "must contain a label.")
            }
            if let windowTitle, !WorkspaceConfig.hasText(windowTitle) {
                throw InvalidSetting("\(prefix).window_title", "must contain the exact client window title.")
            }
            if kind == .macAnchor {
                try rejectFields([
                    ("auto_reconnect", autoReconnect != nil), ("dynamic_resolution", dynamicResolution != nil),
                    ("session_type", sessionType != nil), ("host", host != nil), ("port", port != nil), ("width", width != nil), ("height", height != nil),
                    ("app", app != nil), ("codec", codec != nil), ("fps", fps != nil),
                    ("ssh_target", sshTarget != nil), ("window_title", windowTitle != nil),
                    ("telemetry", telemetry != nil), ("upload_directory", uploadDirectory != nil),
                    ("wake_mac", wakeMAC != nil),
                    ("clipboard_session", clipboardSession != nil),
                    ("username", username != nil), ("certificate_sha256", certificateSHA256 != nil),
                ], prefix: prefix)
                return
            }

            guard let host, WorkspaceConfig.isHost(host) else {
                throw InvalidSetting("\(prefix).host", "must be a DNS name or IP address.")
            }
            if let sessionType, !["x11", "wayland"].contains(sessionType) {
                throw InvalidSetting("\(prefix).session_type", "must be x11 or wayland.")
            }
            guard let width, width > 0 else {
                throw InvalidSetting("\(prefix).width", "must be a positive pixel width.")
            }
            guard let height, height > 0 else {
                throw InvalidSetting("\(prefix).height", "must be a positive pixel height.")
            }
            if let sshTarget, !WorkspaceConfig.isSSHTarget(sshTarget) {
                throw InvalidSetting("\(prefix).ssh_target", "must be an SSH host or user@host destination.")
            }
            if telemetry == true, sshTarget == nil {
                throw InvalidSetting("\(prefix).telemetry", "requires an SSH target (ssh_target).")
            }
            if let uploadDirectory, !HostOperations.isUploadDirectory(uploadDirectory) {
                throw InvalidSetting("\(prefix).upload_directory", "must begin with ~/ or / and use folder names such as Downloads.")
            }
            if let wakeMAC, !HostOperations.isWakeMAC(wakeMAC) {
                throw InvalidSetting("\(prefix).wake_mac", "must be a device address such as 02:00:00:00:00:01.")
            }
            if let clipboardSession,
               sshTarget == nil || clipboardSession == "-" || !WorkspaceConfig.matches(clipboardSession, "[A-Za-z0-9_-]{1,32}") {
                throw InvalidSetting("\(prefix).clipboard_session", "requires ssh_target and a graphical login ID.")
            }

            if kind == .rdp {
                guard let port, (1...65535).contains(port) else {
                    throw InvalidSetting("\(prefix).port", "must be in 1...65535.")
                }
                if let username, !WorkspaceConfig.hasText(username) || username.utf8.count > 255 ||
                    username.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                    throw InvalidSetting("\(prefix).username", "must contain a valid user name.")
                }
                if let certificateSHA256,
                   !WorkspaceConfig.matches(certificateSHA256, "[A-Fa-f0-9]{64}|(?:[A-Fa-f0-9]{2}:){31}[A-Fa-f0-9]{2}") {
                    throw InvalidSetting("\(prefix).certificate_sha256", "must contain a SHA-256 certificate fingerprint.")
                }
                try rejectFields([("app", app != nil), ("codec", codec != nil), ("fps", fps != nil)], prefix: prefix)
            } else {
                try rejectFields([("dynamic_resolution", dynamicResolution != nil),
                                  ("port", port != nil), ("username", username != nil),
                                  ("certificate_sha256", certificateSHA256 != nil)], prefix: prefix)
                guard let app, WorkspaceConfig.hasText(app) else {
                    throw InvalidSetting("\(prefix).app", "must name a Sunshine app.")
                }
                guard codec == "h264" else {
                    throw InvalidSetting("\(prefix).codec", "must be h264.")
                }
                guard let fps, fps > 0 else {
                    throw InvalidSetting("\(prefix).fps", "must be a positive frame rate.")
                }
            }
        }

        private func rejectFields(_ fields: [(name: String, present: Bool)], prefix: String) throws {
            if let field = fields.first(where: { $0.present }) {
                throw InvalidSetting("\(prefix).\(field.name)", "is unavailable for \(kind.rawValue).")
            }
        }
    }

    struct Cotal: Decodable {
        private var optIn: Bool?
        private var path: String?
        private var spaceName: String?
        private var assignments: [String: String]?

        var enabled: Bool { optIn ?? false }
        var executablePath: String { path ?? "~/.local/bin/cotal" }
        var executable: URL { WorkspaceConfig.resolveHomeRelativePath(executablePath) }
        var space: String { spaceName ?? "main" }
        var agentTiles: [String: String] { assignments ?? [:] }

        var fields: [String: String] {
            ["enabled": optIn.map(String.init), "executable": path.map(tomlString),
             "space": spaceName.map(tomlString)].compactMapValues { $0 }
        }

        private enum CodingKeys: String, CodingKey {
            case optIn = "enabled"
            case path = "executable"
            case spaceName = "space"
            case assignments = "agent_tiles"
        }
    }

    struct Navigator: Decodable, Equatable {
        let order: [String]?
        let hidden: [String]?

        var fields: [String: String] {
            ["order": order, "hidden": hidden].compactMapValues { $0 }.mapValues(tomlArray)
        }
    }

    let window: Window
    let clipboard: Clipboard
    let tiles: [Tile]
    let cotal: Cotal
    let navigator: Navigator?
    let workspaces: [String: [String]]

    var desktopOrder: [String] { navigator?.order ?? [] }
    var hiddenTiles: [String] { navigator?.hidden ?? [] }

    private enum CodingKeys: CodingKey { case window, clipboard, tiles, cotal, navigator, workspaces }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        window = try values.decode(Window.self, forKey: .window)
        clipboard = try values.decode(Clipboard.self, forKey: .clipboard)
        tiles = try values.decode([Tile].self, forKey: .tiles)
        cotal = try values.decodeIfPresent(Cotal.self, forKey: .cotal) ?? Cotal()
        navigator = try values.decodeIfPresent(Navigator.self, forKey: .navigator)
        workspaces = try values.decodeIfPresent([String: [String]].self, forKey: .workspaces) ?? [:]
    }

    func tile(forAgent name: String) -> Tile? {
        guard let id = cotal.agentTiles[name] else { return nil }
        return tiles.first { $0.id == id }
    }

    private static func resolveHomeRelativePath(_ raw: String) -> URL {
        if raw.hasPrefix("~/") {
            return FileManager.default
                .homeDirectoryForCurrentUser
                .appendingPathComponent(String(raw.dropFirst(2)))
        }
        return URL(fileURLWithPath: raw)
    }

    static func load(_ data: Data) throws -> WorkspaceConfig {
        let config = try TOMLDecoder().decode(WorkspaceConfig.self, from: data)
        try config.validate()
        return config
    }

    private func validate() throws {
        guard window.zoomHotkey != window.macHotkey else {
            throw InvalidSetting("window.mac_hotkey", "must differ from window.zoom_hotkey.")
        }
        if tiles.contains(where: { $0.kind == .moonlight }) {
            let hotkeys = [("window.zoom_hotkey", window.zoomHotkey), ("window.mac_hotkey", window.macHotkey)]
            for (field, key) in hotkeys where key.modifiers == ["shift", "ctrl", "opt"] && key.key == "q" {
                throw InvalidSetting(field, "is reserved for disconnecting a focused Moonlight stream.")
            }
        }
        guard ["focused", "shared", "mac_to_guest", "none"].contains(clipboard.mode) else {
            throw InvalidSetting("clipboard.mode", "must be focused, shared, mac_to_guest, or none.")
        }
        guard (1...1_048_576).contains(clipboard.maxBytes) else {
            throw InvalidSetting("clipboard.max_bytes", "must be in 1...1048576.")
        }
        let path = cotal.executablePath
        guard !path.utf8.contains(0),
              (path.hasPrefix("/") && path.count > 1) || (path.hasPrefix("~/") && path.count > 2) else {
            throw InvalidSetting("cotal.executable", "must be an absolute path or begin with ~/.")
        }
        guard Self.matches(cotal.space, "[A-Za-z0-9_][A-Za-z0-9_.-]*") else {
            throw InvalidSetting("cotal.space", "must name a space.")
        }
        guard tiles.filter({ $0.kind == .macAnchor }).count == 1 else {
            throw InvalidSetting("tiles.kind", "must include exactly one mac_anchor tile.")
        }

        var ids: Set<String> = []
        var titlesByKind: [Kind: Set<String>] = [:]
        for tile in tiles {
            guard Self.hasText(tile.id), ids.insert(tile.id).inserted else {
                throw InvalidSetting("tiles[\(tile.id)].id", "must be nonempty and unique.")
            }
            try tile.validate()
            if let title = tile.windowTitle, !titlesByKind[tile.kind, default: []].insert(title).inserted {
                throw InvalidSetting("tiles[\(tile.id)].window_title", "must be unique within its client.")
            }
        }
        for (agent, id) in cotal.agentTiles where !ids.contains(id) {
            throw InvalidSetting("cotal.agent_tiles.\(agent)", "references an unknown tile.")
        }
        let desktops = Set(tiles.filter { $0.kind != .macAnchor }.map(\.id))
        func validateIDs(_ list: [String], field: String) throws {
            guard Set(list).count == list.count, desktops.isSuperset(of: list) else {
                throw InvalidSetting(field, "must list each configured desktop ID at most once.")
            }
        }
        try validateIDs(desktopOrder, field: "navigator.order")
        try validateIDs(hiddenTiles, field: "navigator.hidden")
        for (name, ids) in workspaces {
            guard Self.hasText(name) else { throw InvalidSetting("workspaces", "requires a nonempty name.") }
            try validateIDs(ids, field: "workspaces.\(name)")
        }
    }

    private static func hasText(_ string: String) -> Bool {
        !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func matches(_ string: String, _ pattern: String) -> Bool {
        string.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
    }

    private static func isHost(_ host: String) -> Bool {
        var ipv6 = in6_addr()
        if !host.contains("\0"), inet_pton(AF_INET6, host, &ipv6) == 1 { return true }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return name.utf8.count <= 253 && name.components(separatedBy: ".").allSatisfy { label in
            matches(label, "[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?")
        }
    }

    static func isSSHTarget(_ target: String) -> Bool {
        let parts = target.components(separatedBy: "@")
        if parts.count == 1 {
            return matches(parts[0], "[A-Za-z0-9_][A-Za-z0-9_.-]*")
        }
        return parts.count == 2 && parts.allSatisfy { matches($0, "[A-Za-z0-9_][A-Za-z0-9_.-]*") }
    }
}
