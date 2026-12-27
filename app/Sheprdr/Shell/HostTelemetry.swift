import Foundation

struct HostTelemetry: Equatable, Sendable {
    let cpuPercent: Int
    let memoryUsedMiB: Int
    let memoryTotalMiB: Int
    let gpuPercent: Int?
    let gpuTemperatureC: Int?
    let vramUsedMiB: Int?
    let vramTotalMiB: Int?

    static let command = """
    head -n 1 /proc/stat; sleep 0.25; head -n 1 /proc/stat; \
    grep -E '^(MemTotal|MemAvailable):' /proc/meminfo; \
    nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total \
    --format=csv,noheader,nounits 2>/dev/null | head -n 1
    """

    static func parse(_ data: Data) -> HostTelemetry? {
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.count >= 4, let before = ticks(lines[0]), let after = ticks(lines[1]),
              zip(before, after).allSatisfy({ $0 <= $1 }),
              let total = memory(lines[2], label: "MemTotal:"), total >= 1024,
              let available = memory(lines[3], label: "MemAvailable:"), (0...total).contains(available)
        else { return nil }
        let deltas = zip(before, after).map { Double($1 - $0) }
        let elapsed = deltas.reduce(0, +)
        guard elapsed > 0 else { return nil }
        let idle = deltas[3] + deltas[4]
        let gpu = gpuValues(lines.dropFirst(4).first)
        return HostTelemetry(cpuPercent: Int((100 * (1 - idle / elapsed)).rounded()),
                             memoryUsedMiB: (total - available) / 1024, memoryTotalMiB: total / 1024,
                             gpuPercent: gpu?.load, gpuTemperatureC: gpu?.temperature,
                             vramUsedMiB: gpu?.used, vramTotalMiB: gpu?.total)
    }

    private static func ticks(_ line: Substring) -> [UInt64]? {
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.first == "cpu" else { return nil }
        // Linux already includes guest and guest_nice in user and nice.
        let counters = fields.dropFirst().prefix(8).compactMap { UInt64($0) }
        return counters.count == 8 ? counters : nil
    }

    private static func memory(_ line: Substring, label: String) -> Int? {
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count == 3, fields[0] == label, fields[2] == "kB" else { return nil }
        return Int(fields[1])
    }

    private static func gpuValues(_ line: Substring?) -> (load: Int?, temperature: Int?, used: Int?, total: Int?)? {
        guard let fields = line?.split(separator: ",", omittingEmptySubsequences: false), fields.count == 4
        else { return nil }
        let values = fields.map { Int($0.trimmingCharacters(in: .whitespaces)) }
        let load = values[0].flatMap { (0...100).contains($0) ? $0 : nil }
        let temperature = values[1].flatMap { (0...200).contains($0) ? $0 : nil }
        guard let used = values[2], let total = values[3], used >= 0, total > 0, used <= total
        else { return (load, temperature, nil, nil) }
        return (load, temperature, used, total)
    }
}
