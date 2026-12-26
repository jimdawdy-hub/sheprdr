#if canImport(CSheprdrRDP)
import AppKit
import CSheprdrRDP
import Testing
@testable import SheprdrCompanion

@MainActor @Suite(.serialized)
struct RDPClipboardTests {
    @Test func realSessionAdoptsOwnedClipboardBuffersAndDispatchesOnlyKnownFormats() throws {
        let session: any RDPClipboardSession.Type = RDPDesktopSession.self
        #expect(session == RDPDesktopSession.self)
        func envelope(_ data: Data, _ format: UInt32) throws -> SheprdrRDPClipboardData {
            let owned = try #require(malloc(data.count)?.assumingMemoryBound(to: UInt8.self))
            data.copyBytes(to: owned, count: data.count)
            return .init(data: owned, size: data.count, format: format)
        }
        let text = try GuestPasteText("guest", limit: 32)
        let textValue = try envelope(text.rdpData, SHEPRDR_RDP_CLIPBOARD_TEXT)
        #expect(RDPDesktopSession.clipboardPacket(textValue)?.text(limit: 32)?.text == "guest")
        let dibValue = try envelope(dib, SHEPRDR_RDP_CLIPBOARD_DIB)
        let png = try RDPClipboardImage(dib: dib).png
        let pngValue = try envelope(png, SHEPRDR_RDP_CLIPBOARD_PNG)
        guard case let .dib(bitmap) = RDPDesktopSession.clipboardPacket(dibValue),
              case let .png(encoded) = RDPDesktopSession.clipboardPacket(pngValue) else {
            Issue.record("Image format not preserved")
            return
        }
        #expect(bitmap == dib && encoded == png)
        #expect(RDPDesktopSession.clipboardPacket(.init()) == nil)
        let files = try envelope(dib, 15)
        #expect(RDPDesktopSession.clipboardPacket(files) == nil)
    }

    final class Peer: RDPClipboardSession {
        let target: DesktopInputTarget
        var status = NativeDesktopStatus.ready
        var clipboardReady = true
        var canOfferClipboard = true
        var explicitClipboardFingerprints = Set<Int>()
        var activations = 0
        var active = false
        var offered: [RDPClipboardContent] = []
        var manual = [Bool]()
        var revoked = 0
        func revokeClipboardOffer() { revoked += 1 }
        var next: RDPClipboardPacket?
        var inFlight: RDPClipboardPacket?
        var reads = 0
        var pasted: [RDPClipboardContent] = []
        var terminal = [Bool]()

        init(_ id: String, _ generation: UInt64 = 1) {
            target = .init(id: id, generation: generation, transport: .rdp)
        }
        func setClipboardActive(_ on: Bool) {
            if on && !active { activations += 1 }
            if !on && active { disconnectsWhenDeactivated = disconnects }
            active = on
            if !on { next = nil; inFlight = nil }
        }
        func takeClipboard() -> RDPClipboardPacket? {
            reads += 1
            defer { next = nil }
            return next
        }
        func offerClipboard(_ value: RDPClipboardContent, manual: Bool) -> Bool {
            if !manual && inFlight != nil { return false }
            self.manual.append(manual)
            offered.append(value)
            return true
        }
        func pasteImage(_ image: RDPClipboardImage, terminal: Bool) async throws {
            pasted.append(.image(image))
            self.terminal.append(terminal)
        }
        func paste(_ text: GuestPasteText, terminal: Bool) async throws {
            pasted.append(.text(text))
            self.terminal.append(terminal)
        }
        func present(in view: NativeGuestView) {}
        func key(_ code: UInt16, down: Bool, repeated: Bool) {}
        func pointer(_ event: GuestPointerEvent) {}
        func synchronizeKeys(capsLock: Bool) {}
        var disconnects = 0
        var disconnectsWhenDeactivated: Int?
        func disconnect() { disconnects += 1 }
        var texts: [String] {
            offered.compactMap { if case let .text(t) = $0 { return t.text } else { return nil } }
        }
    }

    private let focused = WorkspaceConfig.Clipboard(mode: "focused", maxBytes: 64)
    private let shared = WorkspaceConfig.Clipboard(mode: "shared", maxBytes: 64)

    private func copy(_ text: String, to board: NSPasteboard) {
        board.clearContents()
        #expect(board.setString(text, forType: .string))
    }

    @Test func disabledModeRevokesFocusAndDeniesAutomaticManualAndPendingTransfers() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let peer = Peer("one")
        let sessions = ["one": peer]
        controller.update(sessions: sessions, focus: peer.target, config: focused)
        copy("first", to: board)
        let queued = try controller.preparePaste(to: peer, terminal: false, limit: 64)
        let untracked = Peer("late")
        let waitingForChannel = try controller.preparePaste(to: untracked, terminal: true, limit: 64)
        try controller.sendCurrent(to: "one")
        let disabled = WorkspaceConfig.Clipboard(mode: "none", maxBytes: 64)
        controller.update(sessions: sessions, focus: peer.target, config: disabled)
        #expect(!peer.active)
        copy("private", to: board)
        controller.poll()
        #expect(throws: GuestPasteError.self) { try controller.sendCurrent(to: "one") }
        #expect(throws: GuestPasteError.self) { _ = try controller.preparePaste(to: peer, terminal: false, limit: 64) }
        await #expect(throws: GuestPasteError.self) { try await queued() }
        await #expect(throws: GuestPasteError.self) { try await waitingForChannel() }
        #expect(untracked.pasted.isEmpty)
        peer.next = .unicode(try GuestPasteText("guest", limit: 64).rdpData)
        controller.poll()
        #expect(board.string(forType: .string) == "private")
        #expect(peer.pasted.isEmpty && peer.texts == ["first"])
        let replacement = Peer("one", 2)
        controller.update(sessions: ["one": replacement], focus: replacement.target, config: disabled)
        #expect(!replacement.active)
    }

    @Test func macToGuestOnlySendsNewCopiesAndNeverRequestsGuestData() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let first = Peer("a"), second = Peer("b")
        let both = ["a": first, "b": second]
        let oneWay = WorkspaceConfig.Clipboard(mode: "mac_to_guest", maxBytes: 64)
        copy("preexisting", to: board)
        controller.update(sessions: both, focus: first.target, config: oneWay)
        controller.poll()
        #expect(!first.active && !second.active)
        #expect(first.offered.isEmpty && second.offered.isEmpty)
        first.next = .unicode(try GuestPasteText("private", limit: 64).rdpData)
        controller.poll()
        #expect(board.string(forType: .string) == "preexisting")
        copy("from Mac", to: board)
        controller.poll()
        #expect(first.texts == ["from Mac"] && second.texts == first.texts)
        #expect(first.manual == [true] && second.manual == first.manual)
        let next = Peer("b", 2)
        board.clearContents()
        try #require(board.setData(try RDPClipboardImage(dib: dib).png, forType: .png))
        controller.update(sessions: ["a": first, "b": next], focus: nil, config: oneWay)
        controller.poll()
        for _ in 0..<60 where first.offered.count == 1 { try await Task.sleep(for: .milliseconds(10)) }
        if case .image = first.offered.last {} else { Issue.record("one-way PNG missing") }
        #expect(next.offered.isEmpty && !next.active)
        #expect(first.reads + second.reads + next.reads == 0)
    }

    @Test func pausingOneWaySharingForBroadcastRevokesOutstandingClipboardOffers() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let peer = Peer("unchecked")
        let direction = WorkspaceConfig.Clipboard(mode: "mac_to_guest", maxBytes: 64)
        controller.update(sessions: ["unchecked": peer], focus: nil, config: direction)
        copy("before broadcast", to: board)
        controller.poll()
        try #require(peer.texts == ["before broadcast"])
        controller.update(sessions: [:], focus: nil, config: direction)
        controller.update(sessions: [:], focus: nil, config: direction)
        #expect(peer.revoked == 1)
    }

    @Test func restrictingSharingWithdrawsExistingRDPOffersBeforeTheNextGuestRequest() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let peer = Peer("one")
        let sessions = ["one": peer]
        let direction = WorkspaceConfig.Clipboard(mode: "mac_to_guest", maxBytes: 64)
        let disabled = WorkspaceConfig.Clipboard(mode: "none", maxBytes: 64)
        controller.update(sessions: sessions, focus: nil, config: direction)
        copy("one-way", to: board)
        controller.poll()
        try #require(peer.texts == ["one-way"])
        controller.update(sessions: sessions, focus: nil, config: focused)
        #expect(peer.revoked == 1)
        try controller.sendCurrent(to: "one")
        controller.update(sessions: sessions, focus: peer.target, config: disabled)
        controller.update(sessions: sessions, focus: peer.target, config: disabled)
        #expect(peer.revoked == 2)
        #expect(!peer.active)
    }

    @Test func forwardsOnlyNewCopiesToFocusedGeneration() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let first = Peer("one"), second = Peer("two")
        let sessions = ["one": first, "two": second]
        copy("private", to: board)
        controller.update(sessions: sessions, focus: first.target, config: focused)
        controller.poll()
        #expect(first.active && !second.active)
        #expect(first.offered.isEmpty && second.offered.isEmpty)
        copy("new", to: board)
        controller.update(sessions: sessions, focus: first.target, config: focused)
        controller.poll()
        controller.poll()
        #expect(first.texts == ["new"] && second.offered.isEmpty)
        copy("still private", to: board)
        first.next = .unicode(try GuestPasteText("old peer", limit: 64).rdpData)
        controller.update(sessions: sessions, focus: second.target, config: focused)
        controller.poll()
        #expect(!first.active && second.active)
        #expect(board.string(forType: .string) == "still private")
        #expect(second.offered.isEmpty)
        let replacement = Peer("two", 2)
        controller.update(sessions: ["two": replacement], focus: second.target, config: focused)
        copy("missed", to: board)
        controller.poll()
        #expect(!second.active && !replacement.active && replacement.offered.isEmpty)
        controller.update(sessions: ["two": replacement], focus: replacement.target, config: focused)
        controller.poll()
        #expect(replacement.active && replacement.offered.isEmpty)
        controller.stop()
        copy("after stop", to: board)
        controller.poll()
        #expect(!replacement.active && replacement.offered.isEmpty)
    }

    @Test(arguments: [false, true])
    func newerMacCopySupersedesOutstandingGuestRequest(concealed: Bool) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let peer = Peer("one")
        controller.update(sessions: ["one": peer], focus: peer.target, config: focused)
        peer.inFlight = .unicode(try GuestPasteText("stale", limit: 64).rdpData)
        let item = NSPasteboardItem()
        try #require(item.setString("Mac", forType: .string))
        if concealed { try #require(item.setString("", forType: .init("org.nspasteboard.ConcealedType"))) }
        board.clearContents()
        try #require(board.writeObjects([item]))
        let revision = board.changeCount
        controller.poll()
        peer.next = peer.inFlight
        peer.inFlight = nil
        controller.poll()
        #expect(board.changeCount == revision && board.string(forType: .string) == "Mac")
        #expect(peer.texts == (concealed ? [] : ["Mac"]))
        try #require(peer.active)
        peer.next = .unicode(try GuestPasteText("fresh", limit: 64).rdpData)
        controller.poll()
        #expect(board.string(forType: .string) == "fresh")
    }

    @Test func newerGuestCopySupersedesMacImageDuringConversion() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let peer = Peer("one")
        controller.update(sessions: ["one": peer], focus: peer.target, config: focused)
        board.clearContents()
        let png = try RDPClipboardImage(dib: dib).png
        #expect(board.setData(png, forType: .png))
        controller.poll()
        peer.next = .unicode(try GuestPasteText("newer", limit: 64).rdpData)
        for _ in 0..<150 where peer.next != nil && peer.offered.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(peer.offered.isEmpty)
        #expect(board.string(forType: .string) == "newer")
    }

    @Test func imageSyncOffersBothMacTypesAndDropsWorkOnFocusChange() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let one = Peer("one"), two = Peer("two")
        let sessions = ["one": one, "two": two]
        controller.update(sessions: sessions, focus: nil, config: shared)
        one.next = .dib(dib)
        controller.poll()
        for _ in 0..<150 where two.offered.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let png = try #require(board.data(forType: .png))
        let tiff = try #require(board.data(forType: .tiff))
        guard case let .image(toPeer) = two.offered.first else {
            Issue.record("Image missing")
            return
        }
        #expect(try RDPClipboardImage(png: png).dib == toPeer.dib)
        #expect(try RDPClipboardImage(tiff: tiff).dib == toPeer.dib)
        let count = board.changeCount
        two.next = .png(png)
        controller.poll()
        try await Task.sleep(for: .milliseconds(60))
        controller.poll()
        #expect(one.offered.isEmpty && board.changeCount == count)
        copy("different", to: board)
        controller.poll()
        board.clearContents()
        #expect(board.setData(tiff, forType: .tiff))
        controller.poll()
        for _ in 0..<150 where one.offered.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        guard case let .image(mac) = one.offered.last else {
            Issue.record("Expected Mac image")
            return
        }
        #expect(mac.dib == toPeer.dib)
        copy("before change", to: board)
        controller.poll()
        one.next = .png(png)
        controller.poll()
        controller.update(sessions: sessions, focus: two.target, config: focused)
        try await Task.sleep(for: .milliseconds(60))
        controller.poll()
        #expect(board.string(forType: .string) == "before change")
    }

    @Test func manualImagePushCompletesOffTheClickPathAndDropsRetiredTargets() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let one = Peer("one"), two = Peer("two"), replacement = Peer("two", 2)
        let original = ["one": one, "two": two]
        let updated = ["one": one, "two": replacement]
        var states = [String: String]()
        controller.onStatus = { states[$0] = $1 }
        board.clearContents()
        let png = try RDPClipboardImage(dib: dib).png
        #expect(board.setData(png, forType: .png))
        controller.update(sessions: original, focus: one.target, config: focused)
        try controller.sendCurrent(to: "one")
        #expect(one.offered.isEmpty)
        controller.update(sessions: original, focus: two.target, config: focused)
        try controller.sendCurrent(to: "two")
        #expect(two.offered.isEmpty)
        controller.update(sessions: updated, focus: replacement.target, config: focused)
        try controller.sendCurrent(to: "two")
        #expect(replacement.offered.isEmpty)
        for _ in 0..<150 where states["two"] != "sent" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(states["two"] == "sent" && replacement.manual == [true])
        #expect(one.offered.isEmpty && two.offered.isEmpty)
        board.clearContents()
        #expect(board.setData(Data([1, 2]), forType: .png))
        try controller.sendCurrent(to: "two")
        for _ in 0..<150 where states["two"] != "invalid_clipboard_data" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(states["two"] == "invalid_clipboard_data" && replacement.manual == [true])
    }

    @Test func explicitPasteSnapshotsOneValueAndRechecksTheLiveTarget() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let session = Peer("one")
        controller.update(sessions: ["one": session], focus: session.target, config: focused)
        copy("first", to: board)
        let first = try controller.preparePaste(to: session, terminal: true, limit: 64)
        let image = try RDPClipboardImage(dib: dib)
        board.clearContents()
        #expect(board.setData(try #require(image.tiff), forType: .tiff))
        let second = try controller.preparePaste(to: session, terminal: false, limit: 64)
        try controller.sendCurrent(to: "one")
        copy("new", to: board)
        try await first()
        try await second()
        for _ in 0..<150 where session.offered.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.terminal == [true, false])
        guard case let .text(text) = session.pasted.first, case let .image(snapshot) = session.pasted.last,
              case let .image(manual) = session.offered.first else {
            Issue.record("Expected the original text and the two image transfers")
            return
        }
        #expect(text.text == "first")
        #expect(snapshot.dib == image.dib && manual.dib == image.dib && session.manual == [true])
        let stale = try controller.preparePaste(to: session, terminal: false, limit: 64)
        controller.update(sessions: ["one": Peer("one", 2)], focus: nil, config: focused)
        await #expect(throws: GuestPasteError.unavailable) { try await stale() }
        #expect(session.pasted.count == 2)
    }

    @Test func delayedEchoCannotReplayAnEarlierTargetedCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let first = Peer("a"), second = Peer("b")
        let sessions = ["a": first, "b": second]
        controller.update(sessions: sessions, focus: first.target, config: shared)
        for value in ["first", "second"] {
            let item = NSPasteboardItem()
            try #require(item.setString("", forType: .init("org.nspasteboard.TransientType")))
            try #require(item.setString(value, forType: .string))
            board.clearContents()
            try #require(board.writeObjects([item]))
            controller.poll()
            if value == "first" {
                try controller.sendCurrent(to: "a")
            } else {
                let paste = try controller.preparePaste(to: first, terminal: false, limit: 64)
                try await paste()
            }
        }
        let revision = board.changeCount
        for text in ["first", "second"] {
            first.next = .unicode(try GuestPasteText(text, limit: 64).rdpData)
            controller.poll()
        }
        #expect(board.changeCount == revision && second.offered.isEmpty)
        for text in ["fresh", "first"] {
            first.next = .unicode(try GuestPasteText(text, limit: 64).rdpData)
            controller.poll()
        }
        #expect(second.texts == ["fresh", "first"])
    }

    @Test(arguments: ["paste", "broadcast", "push"])
    func explicitPrivateCopyCannotEchoToOtherDesktops(_ action: String) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let first = Peer("a"), second = Peer("b")
        let sessions = ["a": first, "b": second]
        controller.update(sessions: sessions, focus: first.target, config: shared)
        let marker = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let item = NSPasteboardItem()
        try #require(item.setString("", forType: marker))
        try #require(item.setString("private", forType: .string))
        board.clearContents()
        try #require(board.writeObjects([item]))
        controller.poll()
        if action == "broadcast" { controller.update(sessions: [:], focus: nil, config: shared) }
        if action == "push" {
            try controller.sendCurrent(to: "a")
            #expect(first.texts == ["private"])
            controller.update(sessions: [:], focus: nil, config: shared)
        } else {
            let paste = try controller.preparePaste(to: first, terminal: false, limit: 64)
            try await paste()
            #expect(first.pasted.count == 1)
        }
        controller.update(sessions: sessions, focus: first.target, config: shared)
        let revision = board.changeCount
        first.next = .unicode(try GuestPasteText("private", limit: 64).rdpData)
        controller.poll()
        #expect(board.changeCount == revision)
        #expect(board.types?.contains(marker) == true)
        #expect(second.offered.isEmpty)
        first.next = .unicode(try GuestPasteText("new copy", limit: 64).rdpData)
        controller.poll()
        #expect(second.texts == ["new copy"])
    }

    @Test func backgroundSyncSkipsPrivateCopiesAndFileRepresentations() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let session = Peer("one")
        controller.update(sessions: ["one": session], focus: nil, config: shared)
        for type in [NSPasteboard.PasteboardType.fileURL, .init("org.nspasteboard.ConcealedType"),
                     .init("org.nspasteboard.TransientType")] {
            board.clearContents()
            let item = NSPasteboardItem()
            #expect(item.setString("file:///test/fixture", forType: type))
            #expect(item.setString("private", forType: .string))
            #expect(board.writeObjects([item]))
            controller.poll()
        }
        #expect(session.offered.isEmpty)
        copy("safe", to: board)
        controller.poll()
        #expect(session.texts == ["safe"])
    }

    @Test func repeatedGuestCopyReplacesAnInterveningPrivateOrFileItem() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let peer = Peer("one")
        controller.update(sessions: ["one": peer], focus: peer.target, config: focused)
        let packet = RDPClipboardPacket.unicode(try GuestPasteText("A", limit: 64).rdpData)
        peer.next = packet
        controller.poll()
        #expect(board.string(forType: .string) == "A")
        for type in [NSPasteboard.PasteboardType.fileURL, .init("org.nspasteboard.ConcealedType")] {
            board.clearContents()
            let item = NSPasteboardItem()
            #expect(item.setString("file:///test/fixture", forType: type))
            #expect(item.setString("private", forType: .string))
            #expect(board.writeObjects([item]))
            controller.poll()
            #expect(peer.offered.isEmpty)
            peer.next = packet
            controller.poll()
            #expect(board.string(forType: .string) == "A")
            let revision = board.changeCount
            peer.next = packet
            controller.poll()
            #expect(board.changeCount == revision)
        }
    }

    @Test func newMacCopyReadvertisesIdenticalTextAfterUnsupportedGuestFormat() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let peer = Peer("one")
        controller.update(sessions: ["one": peer], focus: peer.target, config: focused)
        copy("A", to: board)
        controller.poll()
        #expect(peer.texts == ["A"])
        // CLIPRDR relinquishes the previous offer on unsupported formats without a Swift packet.
        peer.next = nil
        controller.poll()
        copy("A", to: board)
        controller.poll()
        controller.poll()
        #expect(peer.texts == ["A", "A"])
    }

    @Test func explicitPushCanTargetUnfocusedPeersWhileBackgroundSyncWaitsForACK() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        var states = [String: String]()
        controller.onStatus = { states[$0] = $1 }
        let one = Peer("one"), two = Peer("two")
        let sessions = ["one": one, "two": two]
        copy("explicit", to: board)
        controller.update(sessions: sessions, focus: one.target, config: focused)
        #expect(states == ["one": "focused", "two": "connected"])
        try controller.sendCurrent(to: "two")
        #expect(two.texts == ["explicit"] && two.manual == [true] && states["two"] == "sent")
        two.canOfferClipboard = false
        one.canOfferClipboard = false
        copy("earlier", to: board)
        controller.update(sessions: sessions, focus: one.target, config: focused)
        controller.poll()
        #expect(one.offered.isEmpty && two.texts == ["explicit"])
        copy("latest", to: board)
        controller.poll()
        #expect(one.offered.isEmpty && two.texts == ["explicit"])
        one.canOfferClipboard = true
        two.canOfferClipboard = true
        controller.poll()
        #expect(one.texts == ["latest"] && two.texts == ["explicit"])

        one.canOfferClipboard = false
        copy("stale", to: board)
        controller.poll()
        controller.update(sessions: sessions, focus: two.target, config: focused)
        one.canOfferClipboard = true
        controller.poll()
        controller.update(sessions: sessions, focus: one.target, config: focused)
        controller.poll()
        #expect(one.texts == ["latest"] && two.texts == ["explicit"])
        one.clipboardReady = false
        controller.update(sessions: sessions, focus: one.target, config: focused)
        #expect(states["one"] == "unavailable")
        #expect(throws: GuestPasteError.unavailable) { try controller.sendCurrent(to: "one") }
    }

    @Test func sharedPeerKeepsItsPendingCopyWhenAnotherPeerJoinsOrLeaves() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let one = Peer("one"), two = Peer("two")
        let both = ["one": one, "two": two]
        controller.update(sessions: ["one": one], focus: nil, config: shared)
        one.canOfferClipboard = false
        copy("before join", to: board)
        controller.poll()
        controller.update(sessions: both, focus: nil, config: shared)
        one.canOfferClipboard = true
        controller.poll()
        #expect(one.texts == ["before join"] && two.offered.isEmpty)

        one.canOfferClipboard = false
        copy("before departure", to: board)
        controller.poll()
        controller.update(sessions: ["one": one], focus: nil, config: shared)
        one.canOfferClipboard = true
        controller.poll()
        #expect(one.texts == ["before join", "before departure"])
        #expect(two.texts == ["before departure"] && !two.active)
    }

    @Test func sharedClipboardBaselineBelongsToEachSessionGeneration() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let one = Peer("one"), two = Peer("two"), replacement = Peer("one", 2)
        controller.update(sessions: ["one": one], focus: nil, config: shared)
        copy("between polls", to: board)
        controller.update(sessions: ["one": one, "two": two], focus: nil, config: shared)
        controller.poll()
        #expect(one.texts == ["between polls"] && two.offered.isEmpty)

        one.canOfferClipboard = false
        two.canOfferClipboard = false
        copy("latest", to: board)
        controller.poll()
        copy("newer", to: board)
        let sessions = ["one": replacement, "two": two]
        controller.update(sessions: sessions, focus: nil, config: shared)
        one.canOfferClipboard = true
        two.canOfferClipboard = true
        controller.poll()
        #expect(one.texts == ["between polls"] && replacement.offered.isEmpty)
        #expect(two.texts == ["newer"])

        two.canOfferClipboard = false
        copy("pending before scope change", to: board)
        controller.poll()
        controller.update(sessions: sessions, focus: two.target, config: focused)
        two.canOfferClipboard = true
        controller.poll()
        #expect(two.texts == ["newer"])
    }

    @Test func sharedImageFinishesOnlyForOriginalLiveSessions() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let one = Peer("one"), two = Peer("two"), replacement = Peer("one", 2)
        controller.update(sessions: ["one": one, "two": two], focus: nil, config: shared)
        board.clearContents()
        #expect(board.setData(try RDPClipboardImage(dib: dib).png, forType: .png))
        controller.poll()
        controller.update(sessions: ["one": replacement, "two": two], focus: nil, config: shared)
        for _ in 0..<150 where two.offered.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(two.offered.count == 1)
        #expect(one.offered.isEmpty && replacement.offered.isEmpty)

        copy("keep", to: board)
        controller.poll()
        let change = board.changeCount
        replacement.next = .dib(dib)
        controller.poll()
        controller.update(sessions: ["two": two], focus: nil, config: shared)
        try await Task.sleep(for: .milliseconds(60))
        controller.poll()
        #expect(board.changeCount == change && board.string(forType: .string) == "keep")
        #expect(two.offered.count == 2)
    }

    @Test func remoteUnicodeSynchronizesOnlyInScopeAndWithoutEcho() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RDPClipboardController(pasteboard: board)
        let one = Peer("one"), two = Peer("two")
        let sessions = ["one": one, "two": two]
        controller.update(sessions: sessions, focus: one.target, config: focused)
        let text = try GuestPasteText("first\n🖥", limit: 64)
        one.next = .unicode(text.rdpData)
        controller.poll()
        #expect(board.string(forType: .string) == text.text)
        controller.poll()
        #expect(one.offered.isEmpty && two.offered.isEmpty)

        controller.update(sessions: sessions, focus: nil, config: shared)
        controller.poll()
        #expect(two.offered.isEmpty)
        let value = try GuestPasteText("second", limit: 64)
        one.next = .unicode(value.rdpData)
        controller.poll()
        #expect(board.string(forType: .string) == value.text)
        let change = board.changeCount
        two.next = .unicode(value.rdpData)
        controller.poll()
        #expect(change == board.changeCount && one.offered.isEmpty)
        #expect(two.texts == ["second"] && two.manual == [false])

        for invalid in [Data([0, 0xd8, 0, 0]), Data([65, 0, 0]), Data([65, 0, 0, 0, 66, 0, 0, 0]),
                        try GuestPasteText(String(repeating: "é", count: 33), limit: 66).rdpData] {
            one.next = .unicode(invalid)
            controller.poll()
            #expect(board.changeCount == change)
        }
        #expect(two.texts == ["second"])
    }

    // Two padded 24-bit BGR rows. The top row is red, green. The bottom is blue, white.
    private let dib = Data([
        40,0,0,0, 2,0,0,0, 2,0,0,0, 1,0,24,0, 0,0,0,0, 16,0,0,0,
        0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0,
        255,0,0, 255,255,255, 0,0, 0,0,255, 0,255,0, 0,0
    ])

    @Test func bitmapPreservesRowsAndColorsAcrossPNGAndTIFF() throws {
        let image = try RDPClipboardImage(dib: dib)
        let fromPNG = try RDPClipboardImage(png: image.png)
        let fromTIFF = try RDPClipboardImage(tiff: #require(image.tiff))
        let color = try #require(NSBitmapImageRep(data: image.png)?.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.95 && color.blueComponent < 0.05)
        for decoded in [image, fromPNG, fromTIFF] {
            #expect(decoded.dib.count == 56)
            #expect(decoded.dib[14] == 32)
            #expect(decoded.dib[40...42] == Data([255, 0, 0]))
            #expect(decoded.dib[48...50] == Data([0, 0, 255]))
        }
        var topDown = dib
        topDown.replaceSubrange(8..<12, with: [254, 255, 255, 255])
        topDown.replaceSubrange(40..<56, with: dib.suffix(8) + dib[40..<48])
        #expect(try RDPClipboardImage(dib: topDown).dib == image.dib)
        #expect(try RDPClipboardImage(dib: image.dib).dib == image.dib)
        for offset in [0, 4, 8, 12, 14, 16, 20, 32] {
            var invalid = dib
            invalid.replaceSubrange(offset..<(offset + 4), with: [0, 0, 0, 128])
            #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(dib: invalid) }
        }
        #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(dib: dib.dropLast()) }
        #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(png: dib) }
        #expect(throws: RDPClipboardError.invalidImage) { try RDPClipboardImage(tiff: image.png) }
    }

    @Test func cliphubUsesOnlySunshinePeersEvenInSharedMode() throws {
        let source = WorkspaceSettingsStore.starter + """

        [[tiles]]
        id = "one"
        label = "RDP desktop"
        kind = "rdp"
        host = "one.test"
        port = 3389
        width = 1280
        height = 800
        ssh_target = "rdp-peer"

        [[tiles]]
        id = "two"
        label = "Sunshine desktop"
        kind = "moonlight"
        host = "two.test"
        app = "Desktop"
        codec = "h264"
        width = 1280
        height = 800
        fps = 30
        ssh_target = "sunshine-peer"
        """
        for mode in ["focused", "shared", "mac_to_guest", "none"] {
            let config = try WorkspaceConfig.load(Data(source.replacingOccurrences(of: "focused", with: mode).utf8))
            let rdp = config.tiles.filter { $0.kind == .rdp }
            #expect(NativeClipboardController(config: config, profiles: rdp) { _ in } == nil)
            if mode == "none" {
                #expect(NativeClipboardController(config: config, profiles: config.tiles) { _ in } == nil)
                continue
            }
            let controller = try #require(NativeClipboardController(config: config, profiles: config.tiles) { _ in })
            #expect(controller.arguments.prefix(2) == ["--mode", mode])
            #expect(controller.arguments.contains { $0.contains("sunshine-peer") })
            #expect(!controller.arguments.contains { $0.contains("rdp-peer") })
        }
    }
}
#endif
