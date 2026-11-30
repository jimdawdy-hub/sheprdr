import Foundation

struct CotalRosterCard: Equatable {
    let name: String
    let status: String
    let activity: String?
    /// True when the agent has no entry in `cotal.agent_tiles` and appears
    /// under the Mac tile. A deliberately mapped Mac agent stays false.
    let unmapped: Bool
}

enum CotalRosterCards {
    static let maxDisplayCharacters = 160

    /// Groups roster agents by configured tile, one array per tile in
    /// `config.tiles` order. Exact-name mapping uses `cotal.agent_tiles`;
    /// agents no tile claims appear under the Mac tile (`mac_anchor`) with
    /// `unmapped` true. Matching uses the raw agent name so sanitising can
    /// never merge two identities; display fields are clipped and stripped
    /// of control characters. Availability state never drops a card; the
    /// caller renders staleness from the roster it passed in.
    static func groups(config: WorkspaceConfig, roster: CotalRoster) -> [[CotalRosterCard]] {
        let tileIDs = Set(config.tiles.map(\.id))
        let macID = config.tiles.first { $0.kind == .macAnchor }?.id
        var cardsByID: [String: [CotalRosterCard]] = [:]
        for agent in roster.agents {
            let mapped = config.cotal.agentTiles[agent.name].flatMap { tileIDs.contains($0) ? $0 : nil }
            guard let tileID = mapped ?? macID else { continue }
            let card = CotalRosterCard(
                name: display(agent.name) ?? "Unnamed agent",
                status: display(agent.reportedStatus) ?? "Unknown",
                activity: display(agent.activity),
                unmapped: mapped == nil && !Self.isMacAgent(agent.name)
            )
            cardsByID[tileID, default: []].append(card)
        }

        return config.tiles.map { cardsByID[$0.id] ?? [] }
    }

    private static func isMacAgent(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "spark" || lower.hasPrefix("mac-")
    }

    private static func display(_ text: String?) -> String? {
        guard let text else { return nil }
        let scalars = text.unicodeScalars.filter { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar == "\u{200C}" || scalar == "\u{200D}"
                || !CharacterSet.controlCharacters.contains(scalar)
        }
        let collapsed = String(String.UnicodeScalarView(scalars))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > maxDisplayCharacters else { return collapsed }
        return String(collapsed.prefix(maxDisplayCharacters)) + "…"
    }
}
