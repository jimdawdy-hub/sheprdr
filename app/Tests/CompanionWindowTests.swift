import Foundation
import Testing
@testable import SheprdrCompanion

struct CompanionWindowTests {
    private let desktop = CompanionWindowID(bundleID: "example.rdp", title: "Desktop")
    private let kubuntu = CompanionWindowID(bundleID: "example.rdp", title: "Kubuntu")

    @Test func selectsExactClientAndTitle() {
        let otherApp = CompanionWindowID(bundleID: "example.other", title: "Desktop")
        let similarTitle = CompanionWindowID(bundleID: "example.rdp", title: "Desktop Setup")

        #expect(desktop.match(in: [kubuntu, otherApp, desktop]) == .unique(2))
        #expect(desktop.match(in: [otherApp, similarTitle]) == .missing)
    }

    @Test func findsTheCurrentWindowAfterReconnect() {
        #expect(desktop.match(in: [kubuntu, desktop]) == .unique(1))
        #expect(desktop.match(in: [desktop, kubuntu]) == .unique(0))
    }

    @Test func rejectsAmbiguousWindows() {
        #expect(desktop.match(in: [kubuntu, desktop, desktop]) == .ambiguous)
    }

    @Test func decodesTrialRoster() throws {
        let json = Data(#"[{"name":"codex","window":{"bundleID":"example.rdp","title":"Desktop"}}]"#.utf8)
        let entries = try JSONDecoder().decode([CompanionTrialEntry].self, from: json)

        #expect(entries == [CompanionTrialEntry(name: "codex", window: desktop)])
    }
}
