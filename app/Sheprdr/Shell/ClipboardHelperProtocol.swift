import Foundation

struct ClipboardHelperCommand: Encodable {
    let kind: String
    let target: String?
    var revision: Int?

    func line() throws -> Data {
        var data = try JSONEncoder().encode(self)
        data.append(0x0a)
        return data
    }
}

struct ClipboardHelperStatus: Decodable, Equatable {
    let target: String?
    let state: String
    var revision: Int?
}

struct ClipboardHelperStatusStream {
    private var line = Data()
    private var discarding = false

    mutating func append(_ bytes: Data) -> [ClipboardHelperStatus] {
        let decoder = JSONDecoder()
        var statuses: [ClipboardHelperStatus] = []
        for byte in bytes {
            if byte == 0x0a {
                if !discarding, let status = try? decoder.decode(ClipboardHelperStatus.self, from: line) {
                    statuses.append(status)
                }
                line.removeAll(keepingCapacity: true)
                discarding = false
            } else if line.count == 4_096 {
                discarding = true
            } else if !discarding {
                line.append(byte)
            }
        }
        return statuses
    }
}
