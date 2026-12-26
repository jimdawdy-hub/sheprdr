import Foundation
import TOMLDecoder

enum WorkspaceEditError: LocalizedError {
    case changed(String)
    case layout
    case reserved
    case noProfile

    var errorDescription: String? {
        switch self {
        case let .changed(field):
            return "\(field) changed on disk. Reopen the workspace and retry your edit."
        case .layout:
            return "This TOML layout cannot be edited in Settings. Use [window] and [[tiles]] sections, or edit the file directly."
        case .reserved: return "Control–Option–Shift–Q is reserved for disconnecting Moonlight."
        case .noProfile: return "Select an RDP or Sunshine desktop profile."
        }
    }
}

func tomlArray(_ values: [String]) -> String {
    "[" + values.map(tomlString).joined(separator: ", ") + "]"
}

/// Retains original text around the fields the Settings editor owns.
struct SettingsTOML {
    enum Section: Equatable { case window, tile(Int), table(String), other }

    static func update(_ source: String, section: Section, before: [String: String], after: [String: String]) throws -> String {
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        guard !changed.isEmpty else { return source }
        var pending = changed
        var output = ""
        var cursor = source.startIndex
        var current = Section.other
        var nextTile = 0
        var found = false
        let newline = source.contains("\r\n") ? "\r\n" : "\n"

        func addMissingFields() throws {
            guard current == section else { return }
            for key in pending.sorted() {
                // A present field whose statement could not be located must never be duplicated or silently dropped.
                guard before[key] == nil, let value = after[key] else { throw WorkspaceEditError.layout }
                if output.last?.isNewline != true { output += newline }
                let named = section == .table("cotal.agent_tiles") || section == .table("workspaces")
                let field = named ? tomlString(key) : key
                output += "\(field) = \(value)\(newline)"
            }
            pending.removeAll()
        }

        while cursor < source.endIndex {
            let start = cursor
            var statement: Substring
            var table: TOMLTable?
            repeat {
                let lineEnd = source[cursor...].firstIndex(where: \.isNewline) ?? source.endIndex
                cursor = lineEnd == source.endIndex ? lineEnd : source.index(after: lineEnd)
                statement = source[start..<cursor]
                table = try? TOMLTable(source: String(statement))
            } while table == nil && cursor < source.endIndex
            guard let table else { throw WorkspaceEditError.layout }

            if statement.drop(while: \.isWhitespace).first == "[" {
                try addMissingFields()
                if let items = try? table.array(forKey: "tiles"), items.count == 1,
                   let tile = try? items.table(atIndex: 0), tile.keys.isEmpty {
                    current = .tile(nextTile)
                    nextTile += 1
                } else if let window = try? table.table(forKey: "window"), window.keys.isEmpty {
                    current = .window
                } else if case let .table(name) = section,
                          let group = try? name.split(separator: ".").reduce(table, { try $0.table(forKey: String($1)) }),
                          group.keys.isEmpty {
                    current = section
                } else {
                    current = .other
                }
                found = found || current == section
            } else if current == section, let key = table.keys.first, pending.remove(key) != nil {
                output += try replacingValue(in: statement, with: after[key])
                continue
            }
            output += statement
        }
        if !found, case let .table(name) = section {
            output += "\(newline)[\(name)]\(newline)"
            current = section
            found = true
        }
        try addMissingFields()
        guard found else { throw WorkspaceEditError.layout }
        return output
    }

    private static func replacingValue(in statement: Substring, with replacement: String?) throws -> String {
        // Quoted names can contain an equals sign. Only a complete key accepts a value.
        let separator = statement.indices.first { position in
            statement[position] == "=" && (try? TOMLTable(source: String(statement[...position]) + "0")) != nil
        }
        guard let equals = separator,
              let first = statement[statement.index(after: equals)...].firstIndex(where: { !$0.isWhitespace })
        else { throw WorkspaceEditError.layout }

        // A '#' inside either kind of quoted string belongs to its value. The existing
        // TOML parser tells us which prefix contains a complete key/value assignment.
        let comment = statement[first...].indices.first { position in
            statement[position] == "#" && (try? TOMLTable(source: String(statement[..<position]))) != nil
        } ?? statement.endIndex
        guard let last = statement[first..<comment].lastIndex(where: { !$0.isWhitespace }) else {
            throw WorkspaceEditError.layout
        }
        let suffix = statement[statement.index(after: last)...]
        if let replacement { return String(statement[..<first]) + replacement + suffix }
        return suffix.contains("#") ? String(suffix) : ""
    }
}
