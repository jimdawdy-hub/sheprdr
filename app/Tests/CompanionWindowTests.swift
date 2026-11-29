import Foundation

private struct AssertionFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ actual: CompanionWindowMatch, _ expected: CompanionWindowMatch, _ description: String) throws {
    guard actual == expected else {
        throw AssertionFailure(description: "\(description). Expected \(expected), got \(actual).")
    }
}

@main
enum CompanionWindowTests {
    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        let desktop = CompanionWindowID(bundleID: "example.rdp", title: "Desktop")
        let kubuntu = CompanionWindowID(bundleID: "example.rdp", title: "Kubuntu")
        let otherApp = CompanionWindowID(bundleID: "example.other", title: "Desktop")
        let similarTitle = CompanionWindowID(bundleID: "example.rdp", title: "Desktop Setup")

        try expect(desktop.match(in: [kubuntu, otherApp, desktop]), .unique(2), "Select the configured client and title")
        try expect(desktop.match(in: [desktop, kubuntu]), .unique(0), "Find the current window after reconnect changes its position")
        try expect(desktop.match(in: [otherApp, similarTitle]), .missing, "Reject a different app or a title prefix")
        try expect(desktop.match(in: [kubuntu, desktop, desktop]), .ambiguous, "Reject duplicate window identities")

        let json = Data(#"[{"name":"codex","window":{"bundleID":"example.rdp","title":"Desktop"}}]"#.utf8)
        let entries = try JSONDecoder().decode([CompanionTrialEntry].self, from: json)
        guard entries == [CompanionTrialEntry(name: "codex", window: desktop)] else {
            throw AssertionFailure(description: "The roster fixture must use the window identity selected by the app.")
        }
        print("Companion window identity tests passed")
    }
}
