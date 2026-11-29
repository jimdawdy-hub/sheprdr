import Foundation
import Testing
@testable import SheprdrCompanion

private let appList = Data("""
<root status_code="200">
  <App><AppTitle>Desktop</AppTitle><ID>313377</ID><IsHdrSupported>0</IsHdrSupported></App>
  <App><AppTitle>Editor &amp; Tools</AppTitle><ID>42771</ID></App>
</root>
""".utf8)
private let hostID = "017ea761-1310-4728-a8c1-50c211e52cad"

private func serverInfo(active: Int = 0, id: String = hostID, paired: Int = 1) -> Data {
    Data("""
    <root status_code="200">
      <uniqueid>\(id)</uniqueid><PairStatus>\(paired)</PairStatus><HttpsPort>47984</HttpsPort>
      <appversion>7.1.431.-1</appversion><GfeVersion>3.23.0.74</GfeVersion>
      <currentgame>\(active)</currentgame><state>SUNSHINE_SERVER_\(active == 0 ? "FREE" : "BUSY")</state>
      <ServerCodecModeSupport>259</ServerCodecModeSupport>
    </root>
    """.utf8)
}

@Test func sunshineSelectsExactDesktopAndResumesOnlyThatApp() throws {
    let idle = try SunshineServerInfo(serverInfo())
    #expect(idle.httpsPort == 47984)
    #expect(idle.appVersion == "7.1.431.-1")
    #expect(idle.codecModes == 259)
    #expect(try idle.streamAction(appNamed: "Desktop", list: appList, expectedHost: hostID) == .launch(313377))
    let active = try SunshineServerInfo(serverInfo(active: 313377))
    #expect(try active.streamAction(appNamed: "Desktop", list: appList, expectedHost: hostID) == .resume(313377))
    #expect(throws: SunshineControlError.appMissing) {
        try active.streamAction(appNamed: "desktop", list: appList, expectedHost: hostID)
    }
}

@Test func sunshineRefusesChangedIdentityAndOtherActiveApps() throws {
    let active = try SunshineServerInfo(serverInfo(active: 42771))
    #expect(throws: SunshineControlError.otherAppActive) {
        try active.streamAction(appNamed: "Desktop", list: appList, expectedHost: hostID)
    }
    let changed = try SunshineServerInfo(serverInfo(id: "a-different-server"))
    #expect(throws: SunshineControlError.changedIdentity) {
        try changed.streamAction(appNamed: "Desktop", list: appList, expectedHost: hostID)
    }
    let unpaired = try SunshineServerInfo(serverInfo(paired: 0))
    #expect(throws: SunshineControlError.notPaired) {
        try unpaired.streamAction(appNamed: "Desktop", list: appList, expectedHost: hostID)
    }
}

@Test(arguments: [
    Data("<root status_code=\"401\"><uniqueid>spoof</uniqueid></root>".utf8),
    Data("<!DOCTYPE root [<!ENTITY ident \"example\">]><root status_code=\"200\">&ident;</root>".utf8),
    Data("<root status_code=\"200\"><uniqueid>a</uniqueid><uniqueid>b</uniqueid></root>".utf8),
])
func sunshineRejectsInvalidXMLResponses(_ xml: Data) {
    #expect(throws: (any Error).self) { _ = try SunshineServerInfo(xml) }
}
