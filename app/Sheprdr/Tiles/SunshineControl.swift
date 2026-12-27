import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum SunshineControlError: LocalizedError, Equatable {
    case invalidResponse, changedIdentity, notPaired, appMissing, otherAppActive
    case identityUnavailable, connectionUnavailable, networkUnavailable, invalidPin

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Sunshine returned an invalid response."
        case .changedIdentity: return "The Sunshine server identity changed."
        case .notPaired: return "Pair this Mac with the Sunshine server first."
        case .appMissing: return "The configured Sunshine application is unavailable."
        case .otherAppActive: return "Sunshine is running a different application."
        case .identityUnavailable: return "Sheprdr could not access its Sunshine client identity."
        case .connectionUnavailable: return "Sheprdr could not connect to the configured Sunshine server."
        case .networkUnavailable: return "Sunshine is unreachable. Check the host name, network connection and Sunshine service."
        case .invalidPin: return "Sunshine pairing did not verify the PIN."
        }
    }
}

struct SunshineReply {
    fileprivate let root: Element

    init(_ data: Data) throws {
        guard data.count <= 256 * 1024, let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE") else { throw SunshineControlError.invalidResponse }
        let parser = XMLParser(data: data)
        let tree = Tree()
        parser.shouldResolveExternalEntities = false
        parser.delegate = tree
        guard parser.parse(), let root = tree.root, root.name == "root", root.statusCode == "200" else {
            throw SunshineControlError.invalidResponse
        }
        self.root = root
    }

    func value(_ name: String) throws -> String { try root.value(name) }

    fileprivate final class Element {
        let name: String
        let statusCode: String?
        var text = ""
        var children: [Element] = []

        init(name: String, statusCode: String?) {
            self.name = name
            self.statusCode = statusCode
        }

        func value(_ name: String, required: Bool = true) throws -> String {
            let matches = children.filter { $0.name == name }
            if matches.isEmpty && !required { return "" }
            guard matches.count == 1, let element = matches.first, element.children.isEmpty else {
                throw SunshineControlError.invalidResponse
            }
            return element.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private final class Tree: NSObject, XMLParserDelegate {
        var root: Element?
        var stack: [Element] = []
        var count = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            guard stack.count < 16, count < 2048 else {
                parser.abortParsing()
                return
            }
            count += 1
            let element = Element(name: name, statusCode: attributes["status_code"])
            if let parent = stack.last {
                parent.children.append(element)
            } else {
                root = element
            }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            stack.last?.text.append(text)
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            if let text = String(data: data, encoding: .utf8) {
                stack.last?.text.append(text)
            } else {
                parser.abortParsing()
            }
        }
    }
}

struct SunshineServerInfo {
    enum StreamAction: Equatable {
        case launch(Int)
        case resume(Int)

        var appID: Int {
            switch self {
            case let .launch(id), let .resume(id): return id
            }
        }

        var endpoint: String {
            switch self {
            case .launch: return "launch"
            case .resume: return "resume"
            }
        }
    }

    let id: String
    let paired: Bool
    let isSunshine: Bool
    let httpsPort: UInt16
    let appVersion: String
    let gfeVersion: String?
    let codecModes: UInt32
    private let activeApp: Int
    private let busy: Bool

    init(_ data: Data) throws {
        let root = try SunshineReply(data).root
        let id = try root.value("uniqueid")
        let pairStatus = try root.value("PairStatus")
        let appVersion = try root.value("appversion")
        let gfeVersion = try root.value("GfeVersion", required: false)
        let port = try root.value("HttpsPort", required: false)
        let codecs = try root.value("ServerCodecModeSupport", required: false)
        let state = try root.value("state")
        let busy = state.hasSuffix("_SERVER_BUSY")
        guard !id.isEmpty, id.utf8.count <= 128, pairStatus == "0" || pairStatus == "1",
              busy || state.hasSuffix("_SERVER_FREE"),
              Self.validVersion(appVersion), gfeVersion.isEmpty || Self.validVersion(gfeVersion),
              let active = Int(try root.value("currentgame")), (0...Int(Int32.max)).contains(active),
              let parsedPort = UInt16(port.isEmpty || port == "0" ? "47984" : port), parsedPort != 0,
              let capabilities = UInt32(codecs.isEmpty ? "0" : codecs) else {
            throw SunshineControlError.invalidResponse
        }
        self.id = id
        self.paired = pairStatus == "1"
        self.httpsPort = parsedPort
        self.appVersion = appVersion
        self.gfeVersion = gfeVersion.isEmpty ? nil : gfeVersion
        self.codecModes = capabilities
        self.activeApp = active
        self.isSunshine = state == "SUNSHINE_SERVER_BUSY" || state == "SUNSHINE_SERVER_FREE"
        self.busy = busy
    }

    func streamAction(appNamed: String, list: Data, expectedHost: String) throws -> StreamAction {
        guard id == expectedHost else { throw SunshineControlError.changedIdentity }
        guard paired else { throw SunshineControlError.notPaired }
        let app = try Self.applicationID(named: appNamed, list: list)
        if activeApp == app { return .resume(app) }
        guard activeApp == 0 && !busy else { throw SunshineControlError.otherAppActive }
        return .launch(app)
    }

    static func applicationID(named appNamed: String, list: Data) throws -> Int {
        let root = try SunshineReply(list).root
        var matching: [Int] = []
        var ids: Set<Int> = []
        for entry in root.children where entry.name == "App" {
            let title = try entry.value("AppTitle")
            guard let id = Int(try entry.value("ID")), (1...Int(Int32.max)).contains(id), ids.insert(id).inserted else {
                throw SunshineControlError.invalidResponse
            }
            if title == appNamed { matching.append(id) }
        }
        guard matching.count == 1, let app = matching.first else { throw SunshineControlError.appMissing }
        return app
    }

    private static func validVersion(_ version: String) -> Bool {
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 4, let build = components.last else { return false }
        // Sunshine's fourth component is -1 on the live server.
        return components.dropLast().allSatisfy { UInt16($0) != nil } && (build == "-1" || UInt16(build) != nil)
    }
}
