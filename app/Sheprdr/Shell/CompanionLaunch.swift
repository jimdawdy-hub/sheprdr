import Foundation

enum CompanionLaunchError: LocalizedError {
    case usage
    case invalidConfig
    case nativeUnavailable
    case missingDefaultConfig(path: String)
    case unsupportedClientBundle(tileID: String, kind: String)

    static let defaultConfigPath = "~/.config/sheprdr/config.toml"

    var errorDescription: String? {
        switch self {
        case .usage:
            return "Usage: SheprdrCompanion [--config PATH | --native PATH | roster.json] | --list-windows | --check-config PATH (default config: \(CompanionLaunchError.defaultConfigPath))"
        case .invalidConfig:
            return "The workspace configuration is invalid. Fix the reported setting and run --check-config again."
        case .nativeUnavailable:
            return "The native workspace requires a build with the Sheprdr bridge SDK."
        case let .missingDefaultConfig(path):
            return "No configuration file at \(path). Copy config.example.toml to ~/.config/sheprdr/config.toml or pass --config PATH."
        case let .unsupportedClientBundle(tileID, kind):
            return "Tile \(tileID) has kind \(kind). The focus companion supports mac_anchor, rdp, and moonlight."
        }
    }
}

enum CompanionLaunchPlan: Equatable {
    case usageError
    case listWindows
    case checkConfig(path: String)
    case launchRoster(path: String)
    /// path nil means the default location under the user's home.
    case launchConfig(path: String?)
    case launchNative(path: String?)

    static func resolve(arguments: [String], nativeByDefault: Bool = false) -> CompanionLaunchPlan {
        let arguments = Array(arguments.dropFirst())
        switch arguments.first {
        case nil:
            return nativeByDefault ? .launchNative(path: nil) : .launchConfig(path: nil)
        case "--list-windows":
            guard arguments.count == 1 else { return .usageError }
            return .listWindows
        case "--check-config":
            guard arguments.count == 2, !arguments[1].hasPrefix("-") else { return .usageError }
            return .checkConfig(path: arguments[1])
        case "--config", "--native":
            guard arguments.count <= 2, arguments.count == 1 || !arguments[1].hasPrefix("-") else {
                return .usageError
            }
            let path = arguments.count == 2 ? arguments[1] : nil
            return arguments[0] == "--native" ? .launchNative(path: path) : .launchConfig(path: path)
        default:
            guard arguments.count == 1, !arguments[0].hasPrefix("-") else { return .usageError }
            return .launchRoster(path: arguments[0])
        }
    }
}

enum CompanionClientBundles {
    static let thincast = "com.thincast.rdc.app"
    static let moonlight = "com.moonlight-stream.Moonlight"

    static let all = [thincast, moonlight]

    static let macAnchorKind = "mac_anchor"
    static let rdpKind = "rdp"
    static let moonlightKind = "moonlight"

    static func isSupported(_ bundleID: String) -> Bool { all.contains(bundleID) }

    /// nil for the Mac anchor (it never targets a client window) and for any
    /// kind the companion cannot drive.
    static func bundle(forKind kind: String) -> String? {
        switch kind {
        case rdpKind: return thincast
        case moonlightKind: return moonlight
        default: return nil
        }
    }
}

struct CompanionWorkspaceTile: Encodable {
    let id: String
    let label: String
    let kind: String
    let windowTitle: String?
}

/// What selecting one companion row does. Pure data so the row mapping can
/// be tested without AppKit; CompanionTrial.swift interprets each case.
enum CompanionWorkspaceAction: Equatable {
    /// Selecting the Mac anchor returns to local work and clears the target.
    case macAnchor
    /// Raise this exact client window. Whether it exists right now is a
    /// live question for ClientWindow.select at click time.
    case raise(CompanionWindowID)
    /// Remote tile without window_title: actionable, never guesses a window.
    case needsTitle(tileLabel: String)
    /// Kind the companion cannot drive; reported, never raised.
    case unsupported(tileID: String, kind: String)
}

enum CompanionWorkspaceActions {
    /// One ordered action per configured tile. The client bundle comes from
    /// the tile kind; a remote tile without window_title is actionable but
    /// never preselects a window; an unknown kind is reported.
    static func forTiles(_ tiles: [CompanionWorkspaceTile]) -> [(title: String, action: CompanionWorkspaceAction)] {
        tiles.map { tile in
            if tile.kind == CompanionClientBundles.macAnchorKind {
                return (tile.label, .macAnchor)
            }
            guard let bundleID = CompanionClientBundles.bundle(forKind: tile.kind) else {
                return (tile.label, .unsupported(tileID: tile.id, kind: tile.kind))
            }
            guard let windowTitle = tile.windowTitle else {
                return (tile.label, .needsTitle(tileLabel: tile.label))
            }
            return (tile.label, .raise(CompanionWindowID(bundleID: bundleID, title: windowTitle)))
        }
    }
}

private struct CompanionCheckConfigReport: Encodable {
    let path: String
    let tiles: [CompanionWorkspaceTile]
}

enum CompanionConfigCheck {
    static func json(path: String, tiles: [CompanionWorkspaceTile]) throws -> Data {
        let report = CompanionCheckConfigReport(path: path, tiles: tiles)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }
}

enum CompanionConfigLoader {
    static func defaultConfigURL(homePath: String) -> URL {
        URL(fileURLWithPath: homePath).appendingPathComponent(".config/sheprdr/config.toml")
    }

    static func expand(path: String, homePath: String) -> String {
        path.hasPrefix("~/") ? homePath + path.dropFirst() : path
    }

    /// Reads the given path, or the default location when nil. Throws
    /// missingDefaultConfig (not a raw file error) when the default is absent.
    static func loadConfigData(path: String?, homePath: String) throws -> Data {
        if let path {
            return try Data(contentsOf: URL(fileURLWithPath: expand(path: path, homePath: homePath)))
        }
        let url = defaultConfigURL(homePath: homePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CompanionLaunchError.missingDefaultConfig(path: CompanionLaunchError.defaultConfigPath)
        }
        return try Data(contentsOf: url)
    }
}
