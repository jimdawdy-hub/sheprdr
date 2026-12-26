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
    // A guest can echo several targeted pushes after broadcast or a focus switch.
    var explicitClipboardFingerprints: Set<Int> { get set }
    func setClipboardActive(_ active: Bool)
    func revokeClipboardOffer()
    func takeClipboard() -> RDPClipboardPacket?
    func offerClipboard(_ value: RDPClipboardContent, manual: Bool) -> Bool
    func pasteImage(_ image: RDPClipboardImage, terminal: Bool) async throws
}

@MainActor
final class RDPClipboardController {
    // A matching payload is only an echo while its Mac pasteboard revision is current.
    private struct Copy: Equatable {
        let change: Int
        let fingerprint: Int
    }

    @MainActor private final class Peer {
        let session: any RDPClipboardSession
        let target: DesktopInputTarget
        var active = false
        var joinedAt: Int?
        var pushingImage = false
        var last: Copy?
        var pending: (content: RDPClipboardContent, copy: Copy)?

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
    private var focus: DesktopInputTarget?
    private var statuses: [String: String] = [:]
    private var change = 0
    private var limit = 0
    private var mode = "focused"
    private var disabled: Bool { mode == "none" }
    private var oneWay: Bool { mode == "mac_to_guest" }
    private var revision: UInt64 = 0
    private var converting = false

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
        var reset = limit != config.maxBytes || mode != config.mode
        if mode != config.mode {
            for peer in peers.values { peer.session.revokeClipboardOffer() }
        }
        mode = config.mode
        if disabled {
            if !peers.isEmpty { stop() }
            return
        }
        self.focus = focus
        let shared = mode == "shared" || oneWay
        limit = config.maxBytes
        for (id, peer) in peers {
            guard sessions[id] === peer.session, peer.live else {
                if oneWay { peer.session.revokeClipboardOffer() }
                peer.session.setClipboardActive(false)
                peers[id] = nil
                report(id, "unavailable")
                if peer.active && !shared { reset = true }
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
            let active = shared || session.target == focus
            if peer.active != active {
                if !shared { reset = true }
                peer.joinedAt = shared ? board.changeCount : nil
                peer.last = nil
            }
            peer.active = active
            session.setClipboardActive(active && !oneWay)
            report(id, active ? "focused" : "connected")
        }
        // Never read or advertise preexisting Mac contents when focus changes.
        if reset {
            revision &+= 1
            change = board.changeCount
            for peer in peers.values { peer.pending = nil }
        }
        statuses = statuses.filter { sessions[$0.key] != nil }
    }

    private func local(limit: Int, images: Bool, automatic: Bool = false) throws -> RDPClipboardPacket {
        let types = board.types ?? []
        guard !types.contains(.fileURL) else { throw GuestPasteError.noText }
        // Honor password managers' privacy markers before requesting any pasteboard data.
        if automatic && (types.contains(.init("org.nspasteboard.ConcealedType")) ||
                         types.contains(.init("org.nspasteboard.TransientType"))) {
            throw GuestPasteError.noText
        }
        if images {
            if types.contains(.png), let data = board.data(forType: .png) { return .png(data) }
            if types.contains(.tiff), let data = board.data(forType: .tiff) { return .tiff(data) }
        }
        return .plain(try GuestPasteText(board.string(forType: .string), limit: limit))
    }

    // Capture once at the key event. Never reread the pasteboard after a focus or session change.
    func preparePaste(to session: any NativeDesktopSession, terminal: Bool, limit: Int,
                      stillSelected: @escaping @MainActor () -> Bool = { true }) throws
        -> @MainActor () async throws -> Void {
        guard !disabled else { throw GuestPasteError.unavailable }
        let target = session.target
        let tracked = peers[target.id]?.session === session
        let packet = try local(limit: limit, images: session is any RDPClipboardSession)
        return { [weak self, weak session] in
            try Task.checkCancellation()
            let (value, fingerprint) = try await Task.detached(priority: .userInitiated) {
                let value = try packet.decode(limit: limit)
                return (value, value.fingerprint)
            }.value
            try Task.checkCancellation()
            guard stillSelected(), let self, !self.disabled, let session, session.status == .ready, session.target == target,
                  !tracked || self.peers[target.id]?.session === session else { throw GuestPasteError.unavailable }
            (session as? any RDPClipboardSession)?.explicitClipboardFingerprints.insert(fingerprint)
            switch value {
            case let .text(text): try await session.paste(text, terminal: terminal)
            case let .image(image):
                guard let rdp = session as? any RDPClipboardSession else { throw GuestPasteError.unavailable }
                try await rdp.pasteImage(image, terminal: terminal)
            }
        }
    }

    func sendCurrent(to id: String) throws {
        guard let peer = peers[id], peer.live, !peer.pushingImage,
              peer.session.canOfferClipboard else { throw GuestPasteError.unavailable }
        let currentChange = board.changeCount
        let packet = try local(limit: limit, images: true)
        peer.pending = nil
        if case let .plain(text) = packet {
            let value = RDPClipboardContent.text(text)
            guard push(value, copy: Copy(change: currentChange, fingerprint: value.fingerprint), to: peer)
            else { throw GuestPasteError.unavailable }
            return
        }
        peer.pushingImage = true
        let token = revision, originalFocus = focus
        let conversion = convertImage(packet, incoming: false)
        Task { [weak self, weak peer] in
            let result = await conversion.value
            guard let self, let peer else { return }
            peer.pushingImage = false
            guard self.revision == token, self.focus == originalFocus,
                  self.peers[id] === peer, peer.live else { return }
            guard let (value, fingerprint, _) = result else {
                self.report(id, "invalid_clipboard_data")
                return
            }
            _ = self.push(value, copy: Copy(change: currentChange, fingerprint: fingerprint), to: peer)
        }
    }

    private func push(_ value: RDPClipboardContent, copy: Copy, to peer: Peer) -> Bool {
        guard peer.session.canOfferClipboard, peer.session.offerClipboard(value, manual: true) else {
            report(peer.target.id, "send_failed")
            return false
        }
        if peer.pending?.copy == copy { peer.pending = nil }
        peer.session.explicitClipboardFingerprints.insert(copy.fingerprint)
        peer.last = copy
        report(peer.target.id, "sent")
        return true
    }

    private func convertImage(_ packet: RDPClipboardPacket, incoming: Bool) -> Task<(RDPClipboardContent, Int, Data?)?, Never> {
        let limit = limit
        return Task.detached(priority: .userInitiated) {
            guard let value = try? packet.decode(limit: limit), case let .image(image) = value else { return nil }
            return (value, value.fingerprint, incoming ? image.tiff : nil)
        }
    }

    func poll() {
        guard !converting else { return }
        let active = peers.values.filter { $0.active && $0.live }
        guard !active.isEmpty else { return }
        defer { if !converting { flush(active) } }
        if board.changeCount != change {
            change = board.changeCount
            // A new shared peer must not inherit a copy made before it joined.
            let recipients = active.filter { $0.joinedAt != change }
            for peer in recipients {
                if !oneWay {
                    // Invalidate queued data and drain any older untagged CLIPRDR response.
                    peer.session.setClipboardActive(false)
                    peer.session.setClipboardActive(true)
                }
                peer.pending = nil
            }
            guard !recipients.isEmpty, let packet = try? local(limit: limit, images: true, automatic: true) else { return }
            process(packet, from: nil, active: recipients)
            return
        }
        _ = receiveCopies(from: active)
    }

    private func receiveCopies(from active: [Peer]) -> Bool {
        guard !oneWay else { return false }
        var received = false
        for peer in active where peer.active && peer.live {
            guard let packet = peer.session.takeClipboard() else { continue }
            received = true
            process(packet, from: peer, active: active)
            if converting { break }
        }
        return received
    }

    private func process(_ packet: RDPClipboardPacket, from source: Peer?, active: [Peer]) {
        switch packet {
        case .plain, .unicode:
            if let content = try? packet.decode(limit: limit) {
                publish(content, fingerprint: content.fingerprint, tiff: nil, from: source, active: active)
            } else if let source { report(source.target.id, "invalid_clipboard_data") }
        case .png, .dib, .tiff:
            // Bound work to one conversion. Don't let a slow image replace a newer copy
            // or publish into a different set of focused/connected desktops.
            let token = revision
            converting = true
            let conversion = convertImage(packet, incoming: source != nil)
            Task { [weak self] in
                let result = await conversion.value
                guard let self else { return }
                self.converting = false
                guard self.revision == token, self.board.changeCount == self.change else { return }
                // Shared desktops can join or leave during conversion. Keep only the original,
                // still-live sessions and discard any image from a retired source.
                let active = active.filter { self.peers[$0.target.id] === $0 && $0.active && $0.live }
                guard !active.isEmpty, source == nil || active.contains(where: { $0 === source }) else { return }
                // A guest can copy while the image is encoding. Consume that newer
                // announcement before an older automatic offer can supersede it.
                if self.receiveCopies(from: active) {
                    if !self.converting { self.flush(active) }
                    return
                }
                guard let (value, fingerprint, tiff) = result else {
                    if let source { self.report(source.target.id, "invalid_clipboard_data") }
                    return
                }
                self.publish(value, fingerprint: fingerprint, tiff: tiff, from: source, active: active)
                self.flush(active)
            }
        }
    }

    private func publish(_ content: RDPClipboardContent, fingerprint: Int, tiff: Data?, from source: Peer?, active: [Peer]) {
        guard board.changeCount == change else { return }
        if let source {
            guard source.live, !source.session.explicitClipboardFingerprints.contains(fingerprint) else { return }
            guard source.last != Copy(change: change, fingerprint: fingerprint) else { return }
            let item = NSPasteboardItem()
            switch content {
            case let .text(text):
                guard item.setString(text.text, forType: .string) else { return }
            case let .image(image):
                guard item.setData(image.png, forType: .png) else { return }
                if let tiff { item.setData(tiff, forType: .tiff) }
            }
            board.clearContents()
            guard board.writeObjects([item]) else { return }
            source.session.explicitClipboardFingerprints.removeAll()
            change = board.changeCount
        }
        let copy = Copy(change: change, fingerprint: fingerprint)
        source?.pending = nil
        source?.last = copy
        for peer in active where peer !== source {
            peer.pending = peer.last == copy ? nil : (content, copy)
        }
    }

    private func flush(_ peers: [Peer]) {
        // An untagged ACK or an explicit paste may be in flight. Keep only the newest copy.
        for peer in peers {
            guard let pending = peer.pending, !peer.pushingImage, peer.live, peer.session.canOfferClipboard else { continue }
            peer.pending = nil
            // One-way mode keeps guest reads off and uses the send-only CLIPRDR path.
            if peer.session.offerClipboard(pending.content, manual: oneWay) {
                peer.last = pending.copy
            } else {
                report(peer.target.id, "send_failed")
            }
        }
    }

    func stop() {
        revision &+= 1
        for peer in peers.values { peer.session.setClipboardActive(false) }
        peers.removeAll()
        statuses.removeAll()
    }
}
#endif
