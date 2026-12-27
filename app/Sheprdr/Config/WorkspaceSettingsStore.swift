import Darwin
import Foundation

final class WorkspaceSettingsStore {
    let url: URL
    private(set) var config: WorkspaceConfig
    private var allowMissing: Bool

    static let starter = String(decoding: PackageResources.starter_toml, as: UTF8.self)

    init(url: URL, allowMissing: Bool = true) throws {
        self.url = url.resolvingSymlinksInPath()
        let existing = try Self.read(self.url, allowMissing: allowMissing)
        self.allowMissing = existing == nil
        config = try WorkspaceConfig.load(Data((existing ?? Self.starter).utf8))
    }

    func preview(profile: WorkspaceProfile) throws -> WorkspaceConfig.Tile {
        let text = try Self.read(url, allowMissing: allowMissing) ?? Self.starter
        let updated = try Self.edit(profile, in: text)
        guard let tile = try WorkspaceConfig.load(Data(updated.utf8)).tiles.first(where: { $0.id == profile.id }) else {
            throw WorkspaceEditError.noProfile
        }
        return tile
    }

    @discardableResult
    func save(profile: WorkspaceProfile) throws -> WorkspaceConfig {
        try write { try Self.edit(profile, in: $0) }
    }

    func saveRDPUsername(_ username: String, for original: WorkspaceConfig.Tile) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8))
            guard let tile = current.tiles.first(where: { $0.id == original.id }), tile.hasSameRDPLogin(as: original) else {
                throw WorkspaceEditError.changed("RDP connection settings")
            }
            var profile = WorkspaceProfile(tile: tile)
            profile.username = username
            return try Self.edit(profile, in: source)
        }
    }

    /// Enroll the identity seen by this connection, checking the destination again under the file lock.
    func trustRDP(_ fingerprint: String, for original: WorkspaceConfig.Tile) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8))
            guard original.kind == .rdp, original.certificateSHA256 == nil,
                  let tile = current.tiles.first(where: { $0.id == original.id }), tile.kind == .rdp,
                  tile.host == original.host, tile.port == original.port, tile.username == original.username,
                  tile.certificateSHA256 == nil || tile.normalizedCertificateSHA256 == fingerprint else {
                throw WorkspaceEditError.changed("RDP connection settings")
            }
            var profile = WorkspaceProfile(tile: tile)
            profile.certificateSHA256 = fingerprint
            return try Self.edit(profile, in: source)
        }
    }

    func forgetRDPCertificate(for original: WorkspaceConfig.Tile) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8))
            guard original.certificateSHA256 != nil,
                  let tile = current.tiles.first(where: { $0.hasSameRDPLogin(as: original) }) else {
                throw WorkspaceEditError.changed("RDP connection settings")
            }
            var profile = WorkspaceProfile(tile: tile)
            profile.certificateSHA256 = ""
            return try Self.edit(profile, in: source)
        }
    }

    @discardableResult
    func save(zoomHotkey: String, macHotkey: String, numberShortcuts: Bool? = nil) throws -> WorkspaceConfig {
        let original = config.window
        return try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).window
            let before = current.keybindings
            guard before == original.keybindings else { throw WorkspaceEditError.changed("Keybindings") }
            var after = before
            after["zoom_hotkey"] = tomlString(zoomHotkey)
            after["mac_hotkey"] = tomlString(macHotkey)
            if let numberShortcuts { after["number_shortcuts"] = String(numberShortcuts) }
            let updated = try SettingsTOML.update(source, section: .window, before: before, after: after)
            let window = try WorkspaceConfig.load(Data(updated.utf8)).window
            if [window.zoomHotkey, window.macHotkey].contains(where: { $0.key == "q" && $0.modifiers == ["shift", "ctrl", "opt"] }) {
                throw WorkspaceEditError.reserved
            }
            return updated
        }
    }

    @discardableResult
    func save(clipboardMode: String) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).clipboard.mode
            guard current == config.clipboard.mode else { throw WorkspaceEditError.changed("Clipboard mode") }
            return try SettingsTOML.update(source, section: .table("clipboard"),
                before: ["mode": tomlString(current)], after: ["mode": tomlString(clipboardMode)])
        }
    }

    func saveAutoReconnect(_ enabled: Bool) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).window
            guard current.autoReconnect == config.window.autoReconnect else { throw WorkspaceEditError.changed("Auto-reconnect") }
            let before = config.window.autoReconnect.map { ["auto_reconnect": String($0)] } ?? [:]
            return try SettingsTOML.update(source, section: .window, before: before, after: ["auto_reconnect": String(enabled)])
        }
    }

    func saveFollowFocusAudio(_ enabled: Bool) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).window
            guard current.followFocusAudio == config.window.followFocusAudio else {
                throw WorkspaceEditError.changed("Audio follows focus")
            }
            let before = current.followFocusAudio.map { ["follow_focus_audio": String($0)] } ?? [:]
            return try SettingsTOML.update(source, section: .window, before: before, after: ["follow_focus_audio": String(enabled)])
        }
    }

    @discardableResult
    func saveCotal(enabled: Bool, executable: String, space: String) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).cotal
            guard current.fields == config.cotal.fields else { throw WorkspaceEditError.changed("Cotal settings") }
            return try SettingsTOML.update(source, section: .table("cotal"), before: current.fields,
                after: ["enabled": String(enabled), "executable": tomlString(executable), "space": tomlString(space)])
        }
    }

    @discardableResult
    func assign(agent: String, to tileID: String?) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).cotal
            guard current.enabled, current.fields == config.cotal.fields,
                  current.agentTiles[agent] == config.cotal.agentTiles[agent] else {
                throw WorkspaceEditError.changed("Cotal assignment")
            }
            var assignments = current.agentTiles
            assignments[agent] = tileID
            return try SettingsTOML.update(source, section: .table("cotal.agent_tiles"),
                before: current.agentTiles.mapValues(tomlString), after: assignments.mapValues(tomlString))
        }
    }

    @discardableResult
    func saveArrangement(order: [String], hidden: [String]) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).navigator
            guard current == config.navigator else { throw WorkspaceEditError.changed("Desktop arrangement") }
            let updated = WorkspaceConfig.Navigator(order: order, hidden: hidden)
            return try SettingsTOML.update(source, section: .table("navigator"),
                before: current?.fields ?? [:], after: updated.fields)
        }
    }

    @discardableResult
    func saveWorkspace(name: String, tiles: [String]?) throws -> WorkspaceConfig {
        try write { source in
            let current = try WorkspaceConfig.load(Data(source.utf8)).workspaces
            guard current[name] == config.workspaces[name] else { throw WorkspaceEditError.changed("Workspace") }
            var updated = current
            updated[name] = tiles
            return try SettingsTOML.update(source, section: .table("workspaces"),
                before: current.mapValues(tomlArray), after: updated.mapValues(tomlArray))
        }
    }

    private static func edit(_ profile: WorkspaceProfile, in text: String) throws -> String {
        guard profile.kind != .macAnchor else { throw WorkspaceEditError.noProfile }
        let current = try WorkspaceConfig.load(Data(text.utf8))
        guard let original = profile.original else {
            guard !current.tiles.contains(where: { $0.id == profile.id }) else {
                throw WorkspaceEditError.changed("Profile")
            }
            let newline = text.contains("\r\n") ? "\r\n" : "\n"
            let fields = profile.fields
            let entries = fields.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }
            return text + newline + "[[tiles]]" + newline + entries.joined(separator: newline) + newline
        }
        guard let index = current.tiles.firstIndex(where: { $0.id == profile.id }) else {
            throw WorkspaceEditError.changed("Profile")
        }
        let disk = WorkspaceProfile(tile: current.tiles[index]).fields
        let before = WorkspaceProfile(tile: original).fields
        var values = disk
        let edited = profile.fields
        // Apply the form's changes to the latest disk values so a concurrent edit to a
        // different field, including one in the same profile, survives this save.
        for key in Set(before.keys).union(edited.keys) where before[key] != edited[key] {
            guard disk[key] == before[key] || disk[key] == edited[key] else { throw WorkspaceEditError.changed(key) }
            values[key] = edited[key]
        }
        // A concurrent login or certificate belongs to the endpoint that approved it.
        if original.kind == .rdp || profile.kind == .rdp {
            let identity = ["kind", "host", "port", "username", "certificate_sha256"]
            if identity.contains(where: { edited[$0] != before[$0] }),
               identity.contains(where: { values[$0] != edited[$0] }) {
                throw WorkspaceEditError.changed("RDP connection settings")
            }
        }
        return try SettingsTOML.update(text, section: .tile(index), before: disk, after: values)
    }

    private static func read(_ url: URL, allowMissing: Bool) throws -> String? {
        do { return try String(contentsOf: url, encoding: .utf8) }
        catch let error as CocoaError where allowMissing && error.code == .fileReadNoSuchFile { return nil }
    }

    private func write(_ edit: (String) throws -> String) throws -> WorkspaceConfig {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Serialize cooperating Sheprdr writers on a stable inode (the file itself is replaced).
        let lock = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let existing = try Self.read(url, allowMissing: allowMissing)
        let text = try edit(existing ?? Self.starter)
        let bytes = Data(text.utf8)
        let decoded = try WorkspaceConfig.load(bytes)
        if existing != text { try bytes.write(to: url, options: .atomic) }
        allowMissing = false
        config = decoded
        return decoded
    }
}
