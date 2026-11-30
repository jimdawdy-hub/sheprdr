import Foundation
import Testing

@testable import SheprdrCompanion

/// Loads the repository's real example configuration, the same file the
/// docs tell Jim to copy to ~/.config/sheprdr/config.toml.
private func exampleConfig() throws -> WorkspaceConfig {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // app
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("config.example.toml")
    return try WorkspaceConfig.load(Data(contentsOf: url))
}

private func agent(
    _ name: String,
    status: String? = nil,
    activity: String? = nil
) -> CotalRoster.Agent {
    CotalRoster.Agent(id: "agent-\(name)", name: name, reportedStatus: status, activity: activity)
}

@Suite("CotalRosterCards grouping")
struct CotalRosterCardsGroupingTests {
    @Test("Groups follow config tile order with mapped agents under their tile")
    func tileOrderAndMapping() throws {
        let config = try exampleConfig()
        let roster = CotalRoster(agents: [
            agent("mac-codex", status: "idle"),
            agent("stranger", status: "working"),
            agent("codex", status: "working"),
        ])

        let groups = CotalRosterCards.groups(config: config, roster: roster)

        #expect(groups.count == config.tiles.count)
        // config.example.toml order: mac, vm100, vm104, omarchy.
        #expect(groups[0].map(\.name) == ["mac-codex", "stranger"])
        #expect(groups[1].map(\.name) == ["codex"])
        #expect(groups[2].isEmpty)
        #expect(groups[3].isEmpty)
        // The mapped Mac agent stays distinct from the unmatched overflow.
        #expect(groups[0].first(where: { $0.name == "mac-codex" })?.unmapped == false)
        #expect(groups[0].first(where: { $0.name == "stranger" })?.unmapped == true)
        #expect(groups[1].first?.unmapped == false)
    }

    @Test("Agent order within a group follows the roster order")
    func rosterOrderWithinGroup() throws {
        let config = try exampleConfig()
        let roster = CotalRoster(agents: [
            agent("zeta", status: "idle"),
            agent("codex", status: "working"),
            agent("alpha", status: "idle"),
            agent("codex2", status: "idle"),
        ])
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        // Unmatched agents land under the Mac tile in roster order; only
        // the exact name "codex" is mapped.
        #expect(groups[0].map(\.name) == ["zeta", "alpha", "codex2"])
        #expect(groups[1].map(\.name) == ["codex"])
    }

    @Test("Name matching is exact")
    func exactNameMatching() throws {
        let config = try exampleConfig()
        let roster = CotalRoster(agents: [
            agent("Codex", status: "idle"),
            agent("codex ", status: "idle"),
            agent("codex", status: "idle"),
        ])
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        #expect(groups[0].map(\.name) == ["Codex", "codex"])
        #expect(groups[1].map(\.name) == ["codex"])
    }

    @Test("Empty roster yields one empty group per tile")
    func emptyRoster() throws {
        let config = try exampleConfig()
        let groups = CotalRosterCards.groups(config: config, roster: CotalRoster(agents: []))
        #expect(groups.count == config.tiles.count)
        let isEmpty = groups.allSatisfy(\.isEmpty)
        #expect(isEmpty)
    }

    @Test("Groups cover every agent exactly once")
    func everyAgentPlacedOnce() throws {
        let config = try exampleConfig()
        let names = ["codex", "mac-codex", "a", "b", "c"]
        let roster = CotalRoster(agents: names.map { agent($0, status: "idle") })
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        let placed = groups.flatMap { $0.map(\.name) }.sorted()
        #expect(placed == names.sorted())
    }
}

@Suite("CotalRosterCards field display")
struct CotalRosterCardsFieldTests {
    @Test("Absent reported status displays Unknown; a present unknown status is preserved verbatim")
    func statusDisplay() throws {
        let config = try exampleConfig()
        let roster = CotalRoster(agents: [
            agent("codex"),
            agent("oddball", status: "reviewing"),
        ])
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        let mapped = groups[1].first { $0.name == "codex" }
        #expect(mapped?.status == "Unknown")
        let odd = groups[0].first { $0.name == "oddball" }
        #expect(odd?.status == "reviewing")
        #expect(odd?.unmapped == true)
    }

    @Test("Control characters are removed from display fields")
    func controlCharacters() throws {
        let config = try exampleConfig()
        let roster = CotalRoster(agents: [
            agent("bell-\u{7}agent", status: "work\u{1}ing",
                  activity: "ship\u{0}ping\u{b}\u{7} tokens")
        ])
        let card = try #require(CotalRosterCards.groups(config: config, roster: roster)
            .flatMap { $0 }.first { $0.name.hasPrefix("bell-") })
        #expect(card.name == "bell-agent")
        #expect(card.status == "working")
        #expect(card.activity == "shipping tokens")
    }

    @Test("Tabs and newlines collapse to single spaces")
    func whitespaceCollapse() throws {
        let config = try exampleConfig()
        let roster = CotalRoster(agents: [
            agent("codex", status: "idle", activity: "one\ttwo\nthree   four")
        ])
        let card = try #require(CotalRosterCards.groups(config: config, roster: roster)
            .flatMap { $0 }.first)
        #expect(card.activity == "one two three four")
    }

    @Test("Long display text is clipped with an explicit marker")
    func clipping() throws {
        let config = try exampleConfig()
        let longActivity = String(repeating: "ab ", count: 200)  // 600 characters
        let longName = String(repeating: "n", count: 500)
        let roster = CotalRoster(agents: [
            agent(longName, status: "working", activity: longActivity)
        ])
        let card = try #require(CotalRosterCards.groups(config: config, roster: roster)
            .flatMap { $0 }.first)
        #expect(card.activity?.hasSuffix("…") == true)
        #expect((card.activity?.count ?? 0) <= CotalRosterCards.maxDisplayCharacters + 1)
        #expect((card.name.count) <= CotalRosterCards.maxDisplayCharacters + 1)
        #expect(longActivity.hasPrefix(card.activity?.dropLast() ?? "#"))
    }

    @Test("Missing activity stays nil")
    func missingActivity() throws {
        let config = try exampleConfig()
        let roster = CotalRoster(agents: [agent("codex", status: "idle")])
        let card = try #require(CotalRosterCards.groups(config: config, roster: roster)
            .flatMap { $0 }.first)
        #expect(card.activity == nil)
    }

    @Test("Every availability state still projects a card", arguments: [
        CotalRoster.Availability.loading, .current, .stale,
    ])
    func availabilityStates(_ availability: CotalRoster.Availability) throws {
        let config = try exampleConfig()
        let roster = CotalRoster(availability: availability, agents: [
            agent("codex", status: "working"),
            agent("mac-codex", status: "idle"),
        ])
        let groups = CotalRosterCards.groups(config: config, roster: roster)
        let names = groups.flatMap { $0.map(\.name) }.sorted()
        #expect(names == ["codex", "mac-codex"])
    }
}

@Test func recognizesMacAgentsWithoutClassifyingEveryUnmappedAgentAsLocal() throws {
    let config = try exampleConfig()
    let roster = CotalRoster(agents: [agent("Spark"), agent("mac-codex_2"), agent("unassigned")])
    let mac = CotalRosterCards.groups(config: config, roster: roster)[0]
    #expect(mac.filter { !$0.unmapped }.map(\.name) == ["Spark", "mac-codex_2"])
    #expect(mac.filter(\.unmapped).map(\.name) == ["unassigned"])
}
