#if canImport(CSheprdrRDP)
import AppKit

enum RDPClipboardContent {
    case text(GuestPasteText)
    case image(RDPClipboardImage)

    // Compare normalized wire content without retaining the clipboard after a transfer.
    var fingerprint: Int {
        var hasher = Hasher()
        switch self {
        case let .text(text):
            hasher.combine(0)
            text.rdpData.withUnsafeBytes { hasher.combine(bytes: $0) }
        case let .image(image):
            hasher.combine(1)
            image.dib.withUnsafeBytes { hasher.combine(bytes: $0) }
        }
        return hasher.finalize()
    }
}

enum RDPClipboardPacket {
    case plain(GuestPasteText), unicode(Data), png(Data), dib(Data), tiff(Data)

    func decode(limit: Int) throws -> RDPClipboardContent {
        switch self {
        case let .plain(text): return .text(text)
        case .unicode:
            guard let value = text(limit: limit) else { throw GuestPasteError.unsupportedText }
            return .text(value)
        case let .png(data): return .image(try RDPClipboardImage(png: data))
        case let .tiff(data): return .image(try RDPClipboardImage(tiff: data))
        case let .dib(data): return .image(try RDPClipboardImage(dib: data))
        }
    }

    func text(limit: Int) -> GuestPasteText? {
        guard case let .unicode(data) = self,
              data.count >= 4, data.count <= 4 * limit + 2, data.count.isMultiple(of: 2),
              data.suffix(2) == Data([0, 0]) else { return nil }
        var units = [UInt16](repeating: 0, count: data.count / 2 - 1)
        _ = units.withUnsafeMutableBytes { data.dropLast(2).copyBytes(to: $0) }
        let raw = String(decoding: units, as: UTF16.self)
        guard raw.utf16.elementsEqual(units) else { return nil }
        return try? GuestPasteText(raw.replacingOccurrences(of: "\r\n", with: "\n"), limit: limit)
    }
}

@MainActor
protocol RDPClipboardSession: NativeDesktopSession {
    var clipboardReady: Bool { get }
    var canOfferClipboard: Bool { get }
    func setClipboardActive(_ active: Bool)
    func takeClipboard() -> RDPClipboardPacket?
    func offerClipboard(_ value: RDPClipboardContent, manual: Bool) -> Bool
    func pasteImage(_ image: RDPClipboardImage, terminal: Bool) async throws
}

@MainActor
final class RDPClipboardController {
    @MainActor private final class Peer {
        let session: any RDPClipboardSession
        let target: DesktopInputTarget
        var active = false
        var last: Int?
        var pending: (content: RDPClipboardContent, fingerprint: Int)?

        init(_ session: any RDPClipboardSession) {
            self.session = session
            target = session.target
        }

        var live: Bool {
            session.target == target && session.status == .ready && session.clipboardReady
        }
    }

    private let board: NSPasteboard
    var onStatus: ((String, String) -> Void)?
    private var peers: [String: Peer] = [:]
    private var statuses: [String: String] = [:]
    private var change = 0
    private var limit = 0

    init(pasteboard: NSPasteboard = .general) {
        board = pasteboard
    }

    private func report(_ id: String, _ state: String) {
        guard statuses[id] != state else { return }
        statuses[id] = state
        onStatus?(id, state)
    }

    func update(sessions: [String: any NativeDesktopSession], focus: DesktopInputTarget?,
                config: WorkspaceConfig.Clipboard) {
        var changed = limit != config.maxBytes
        limit = config.maxBytes
        for (id, peer) in peers {
            guard sessions[id] === peer.session, peer.live else {
                peer.session.setClipboardActive(false)
                peers[id] = nil
                report(id, "unavailable")
                if peer.active { changed = true }
                continue
            }
        }
        for (id, session) in sessions {
            guard let session = session as? any RDPClipboardSession, session.target.transport == .rdp,
                  session.target.id == id else { continue }
            guard session.status == .ready, session.clipboardReady else {
                report(id, "unavailable")
                continue
            }
            let peer = peers[id] ?? Peer(session)
            peers[id] = peer
            let active = config.mode == "shared" || session.target == focus
            if peer.active != active {
                changed = true
                peer.last = nil
            }
            peer.active = active
            session.setClipboardActive(active)
            report(id, active ? "focused" : "connected")
        }
        // Never read or advertise preexisting Mac contents when focus changes.
        if changed {
            change = board.changeCount
            for peer in peers.values { peer.pending = nil }
        }
        statuses = statuses.filter { sessions[$0.key] != nil }
    }

    private func local(limit: Int, images: Bool) throws -> RDPClipboardPacket {
        let types = board.types ?? []
        if images {
            if types.contains(.png), let data = board.data(forType: .png) { return .png(data) }
            if types.contains(.tiff), let data = board.data(forType: .tiff) { return .tiff(data) }
        }
        return .plain(try GuestPasteText(board.string(forType: .string), limit: limit))
    }

    // Capture once at the key event. Never reread the pasteboard after a focus or session change.
    func preparePaste(to session: any NativeDesktopSession, terminal: Bool, limit: Int) throws
        -> @MainActor () async throws -> Void {
        let target = session.target
        let tracked = peers[target.id]?.session === session
        let packet = try local(limit: limit, images: session is any RDPClipboardSession)
        return { [weak self, weak session] in
            try Task.checkCancellation()
            let value = try await Task.detached(priority: .userInitiated) { try packet.decode(limit: limit) }.value
            try Task.checkCancellation()
            guard let self, let session, session.status == .ready, session.target == target,
                  !tracked || self.peers[target.id]?.session === session else { throw GuestPasteError.unavailable }
            switch value {
            case let .text(text): try await session.paste(text, terminal: terminal)
            case let .image(image):
                guard let rdp = session as? any RDPClipboardSession else { throw GuestPasteError.unavailable }
                try await rdp.pasteImage(image, terminal: terminal)
            }
        }
    }

    func sendCurrent(to id: String) throws {
        guard let peer = peers[id], peer.live, peer.session.canOfferClipboard else { throw GuestPasteError.unavailable }
        let content = try local(limit: limit, images: true).decode(limit: limit)
        guard peer.session.offerClipboard(content, manual: true) else {
            report(id, "send_failed")
            throw GuestPasteError.unavailable
        }
        peer.pending = nil
        peer.last = content.fingerprint
        report(id, "sent")
    }

    func poll() {
        let active = peers.values.filter { $0.active && $0.live }
        guard !active.isEmpty else { return }
        defer { flush(active) }
        if board.changeCount != change {
            change = board.changeCount
            for peer in active {
                _ = peer.session.takeClipboard()
                peer.pending = nil
            }
            guard let text = try? GuestPasteText(board.string(forType: .string), limit: limit) else { return }
            send(.text(text), to: active)
            return
        }
        for peer in active {
            guard let text = peer.session.takeClipboard()?.text(limit: limit) else { continue }
            let content = RDPClipboardContent.text(text)
            let fingerprint = content.fingerprint
            guard peer.last != fingerprint, board.changeCount == change else { continue }
            board.clearContents()
            guard board.setString(text.text, forType: .string) else { continue }
            change = board.changeCount
            peer.pending = nil
            peer.last = fingerprint
            send(content, to: active.filter { $0 !== peer })
        }
    }

    private func send(_ content: RDPClipboardContent, to peers: [Peer]) {
        let fingerprint = content.fingerprint
        for peer in peers {
            peer.pending = peer.last == fingerprint ? nil : (content, fingerprint)
        }
    }

    private func flush(_ peers: [Peer]) {
        // An untagged ACK or an explicit paste may be in flight. Keep only the newest copy.
        for peer in peers {
            guard let pending = peer.pending, peer.session.canOfferClipboard else { continue }
            peer.pending = nil
            if peer.session.offerClipboard(pending.content, manual: false) {
                peer.last = pending.fingerprint
            } else {
                report(peer.target.id, "send_failed")
            }
        }
    }

    func stop() {
        for peer in peers.values { peer.session.setClipboardActive(false) }
        peers.removeAll()
        statuses.removeAll()
    }
}
#endif
