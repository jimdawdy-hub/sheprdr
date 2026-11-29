import Foundation
import Testing
@testable import SheprdrCompanion

// Phase 1 launch tests. These cover only the pure CompanionLaunch seam:
// argument routing, tile-kind/bundle mapping, workspace row state, config
// file location, and the --check-config report. TOML validation belongs to
// om-pi's WorkspaceConfigTests; the AppKit shell in CompanionTrial.swift is
// verified by the Mac graphical trials, not here.
struct CompanionLaunchTests {
    // MARK: - Argument routing

    @Test func plainArgumentStillRunsRosterTrial() {
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin", "roster.json"])
            == .launchRoster(path: "roster.json"))
    }

    @Test func listWindowsStillRuns() {
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin", "--list-windows"]) == .listWindows)
    }

    @Test func noArgumentsLaunchesWithDefaultConfig() {
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin"]) == .launchConfig(path: nil))
    }

    @Test func bundledIntelsUseTheNativeWorkspaceByDefault() {
        #expect(CompanionLaunchPlan.resolve(arguments: ["Sheprdr"], nativeByDefault: true) == .launchNative(path: nil))
        #expect(CompanionLaunchPlan.resolve(arguments: ["Sheprdr", "--config"], nativeByDefault: true) == .launchConfig(path: nil))
        #expect(CompanionLaunchPlan.resolve(arguments: ["Sheprdr", "--list-windows"], nativeByDefault: true) == .listWindows)
    }

    @Test func configFlagWithoutPathKeepsTheDefault() {
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin", "--config"]) == .launchConfig(path: nil))
    }

    @Test func nativeLaunchIsExplicitAndAcceptsAConfigPath() {
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin", "--native", "~/native.toml"])
            == .launchNative(path: "~/native.toml"))
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin", "--native"]) == .launchNative(path: nil))
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin", "--native", "--list-windows"]) == .usageError)
    }

    @Test(arguments: [
        ("--config", "app/config.toml"),
        ("--config", "~/custom/config.toml"),
        ("--check-config", "config.example.toml"),
    ])
    func configFlagsCarryTheirPath(_ flag: String, _ path: String) {
        let expected = flag == "--config"
            ? CompanionLaunchPlan.launchConfig(path: path)
            : CompanionLaunchPlan.checkConfig(path: path)
        #expect(CompanionLaunchPlan.resolve(arguments: ["bin", flag, path]) == expected)
    }

    @Test(arguments: [
        ["bin", "a.json", "b.json"],
        ["bin", "--config", "one.toml", "two.toml"],
        ["bin", "--check-config"],
        ["bin", "--check-config", "one.toml", "two.toml"],
        ["bin", "--check-config", "--list-windows"],
        ["bin", "--config", "--list-windows"],
        ["bin", "--list-windows", "--config", "a.toml"],
        ["bin", "--unknown"],
    ])
    func malformedArgumentsFallBackToUsage(arguments: [String]) {
        #expect(CompanionLaunchPlan.resolve(arguments: arguments) == .usageError)
    }

    // MARK: - Tile kinds and client bundles

    @Test func tileKindsMapToExistingClientBundles() {
        #expect(CompanionClientBundles.bundle(forKind: "mac_anchor") == nil)
        #expect(CompanionClientBundles.bundle(forKind: "rdp") == CompanionClientBundles.thincast)
        #expect(CompanionClientBundles.bundle(forKind: "moonlight") == CompanionClientBundles.moonlight)
        #expect(CompanionClientBundles.bundle(forKind: "vnc") == nil)
    }

    @Test func existingTrialBundlesStaySupported() {
        #expect(CompanionClientBundles.isSupported("com.thincast.rdc.app"))
        #expect(CompanionClientBundles.isSupported("com.moonlight-stream.Moonlight"))
        #expect(!CompanionClientBundles.isSupported("com.example.other"))
    }

    // MARK: - Workspace rows

    private func tile(_ id: String, _ kind: String, title: String? = nil, label: String? = nil) -> CompanionWorkspaceTile {
        CompanionWorkspaceTile(id: id, label: label ?? id, kind: kind, windowTitle: title)
    }

    private func rdpWindow(_ title: String) -> CompanionWindowID {
        CompanionWindowID(bundleID: CompanionClientBundles.thincast, title: title)
    }

    private func moonlightWindow(_ title: String) -> CompanionWindowID {
        CompanionWindowID(bundleID: CompanionClientBundles.moonlight, title: title)
    }

    @Test func configTilesBecomeOrderedShellActions() {
        let tiles = [
            tile("mac", "mac_anchor", title: "Desktop", label: "Mac"),
            tile("vm100", "rdp", title: "Desktop"),
            tile("vm104", "rdp", title: "Kubuntu"),
            tile("omarchy", "moonlight"),
        ]

        let actions = CompanionWorkspaceActions.forTiles(tiles)

        #expect(actions.map(\.title) == ["Mac", "vm100", "vm104", "omarchy"])
        #expect(actions.map(\.action) == [
            .macAnchor, .raise(rdpWindow("Desktop")), .raise(rdpWindow("Kubuntu")),
            .needsTitle(tileLabel: "omarchy"),
        ])
    }

    @Test func moonlightUsesItsOwnBundleAndExactTitle() {
        let actions = CompanionWorkspaceActions.forTiles([tile("omarchy", "moonlight", title: "Desktop")])
        #expect(actions.map(\.action) == [.raise(moonlightWindow("Desktop"))])
    }

    @Test func unsupportedTileKindHasNoRemoteAction() {
        let actions = CompanionWorkspaceActions.forTiles([tile("odd", "vnc", title: "Desktop")])
        #expect(actions.map(\.action) == [.unsupported(tileID: "odd", kind: "vnc")])
    }

    // MARK: - Config check report

    private struct CheckTile: Decodable, Equatable {
        let id: String
        let label: String
        let kind: String
        let windowTitle: String?
    }

    @Test func checkConfigReportsTilesInConfigOrder() throws {
        let tiles = [
            tile("mac", "mac_anchor", label: "Mac"),
            tile("vm100", "rdp", title: "Desktop", label: "Desktop · VM100"),
        ]

        let data = try CompanionConfigCheck.json(path: "config.toml", tiles: tiles)
        struct Report: Decodable { let path: String; let tiles: [CheckTile] }
        let report = try JSONDecoder().decode(Report.self, from: data)

        #expect(report.path == "config.toml")
        #expect(report.tiles.map(\.id) == ["mac", "vm100"])
        #expect(report.tiles.map(\.kind) == ["mac_anchor", "rdp"])
        #expect(report.tiles[1].windowTitle == "Desktop")
    }

    // MARK: - Config file location

    @Test func defaultConfigPathIsUnderConfigSheprdr() {
        let url = CompanionConfigLoader.defaultConfigURL(homePath: "/Users/tester")
        #expect(url.path == "/Users/tester/.config/sheprdr/config.toml")
    }

    @Test func tildePathsExpandAgainstTheGivenHome() {
        #expect(CompanionConfigLoader.expand(path: "~/a/config.toml", homePath: "/Users/tester")
            == "/Users/tester/a/config.toml")
        #expect(CompanionConfigLoader.expand(path: "plain/config.toml", homePath: "/Users/tester")
            == "plain/config.toml")
        #expect(CompanionConfigLoader.expand(path: "/abs/config.toml", homePath: "/Users/tester")
            == "/abs/config.toml")
    }

    @Test func missingDefaultConfigNamesThePath() throws {
        let missingHome = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sheprdr-missing-home-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: missingHome) }

        do {
            _ = try CompanionConfigLoader.loadConfigData(path: nil, homePath: missingHome)
            Issue.record("Expected a missing-default-config error")
        } catch let error as CompanionLaunchError {
            guard case let .missingDefaultConfig(path) = error else {
                Issue.record("Expected missingDefaultConfig, got \(error)")
                return
            }
            #expect(path == "~/.config/sheprdr/config.toml")
        }
    }

    @Test func loaderReadsDefaultAndExplicitPathsAndRejectsMissingOnes() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sheprdr-loader-\(UUID().uuidString)")
        let home = base.appendingPathComponent("home").path
        let configDir = base.appendingPathComponent("home/.config/sheprdr").path
        try FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base.path) }

        let toml = Data("id = \"seed\"\n".utf8)
        try toml.write(to: URL(fileURLWithPath: configDir + "/config.toml"))
        try toml.write(to: base.appendingPathComponent("explicit.toml"))

        #expect(try CompanionConfigLoader.loadConfigData(path: nil, homePath: home) == toml)
        #expect(try CompanionConfigLoader.loadConfigData(
            path: base.appendingPathComponent("explicit.toml").path, homePath: home) == toml)

        // A path the user typed that does not exist is a plain read error;
        // the shell reports it with the path, not the default-config advice.
        #expect(throws: (any Error).self) {
            _ = try CompanionConfigLoader.loadConfigData(
                path: base.appendingPathComponent("absent.toml").path, homePath: home)
        }
    }
}
