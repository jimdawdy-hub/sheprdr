import Foundation
import Testing
@testable import SheprdrCompanion

struct ClipboardHelperProtocolTests {
    @Test func handlesFragmentedStatusLinesAndRecoversAfterLongInput() {
        var stream = ClipboardHelperStatusStream()
        #expect(stream.append(Data(#"{"target":"vm100","#.utf8)).isEmpty)
        let joined = #""state":"connected"}"# + "\n" +
            String(repeating: "x", count: 5_000) + "\n" +
            #"{"target":"vm104","state":"unavailable"}"# + "\n"
        #expect(stream.append(Data(joined.utf8)) == [
            .init(target: "vm100", state: "connected"),
            .init(target: "vm104", state: "unavailable"),
        ])
    }

    @Test func focusClearAndSendUseOnlyCommandMetadata() throws {
        let cleared = try ClipboardHelperCommand(kind: "focus", target: nil).line()
        let sent = try ClipboardHelperCommand(kind: "send_at", target: "dev guest", revision: 42).line()
        #expect(cleared.last == 0x0a)
        #expect(sent.last == 0x0a)
        #expect(try JSONSerialization.jsonObject(with: cleared) as? [String: String] == ["kind": "focus"])
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary ==
                ["kind": "send_at", "target": "dev guest", "revision": 42])
    }
}
