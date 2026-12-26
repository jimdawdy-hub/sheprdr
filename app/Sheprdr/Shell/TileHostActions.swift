#if canImport(CSheprdrRDP)
import AppKit

/// Follows one card through profile edits, reconnects and changes in visibility.
@MainActor
final class TileHostActions: NSObject {
    private weak var card: NativeTileCard?
    private let operations: HostOperations
    private var profile: WorkspaceConfig.Tile
    private var target: DesktopInputTarget?
    private var poll: Task<Void, Never>?
    private var nextPoll: TimeInterval?

    init(card: NativeTileCard, operations: HostOperations) {
        self.card = card
        self.operations = operations
        profile = card.tile
        super.init()
    }

    deinit { poll?.cancel() }

    func update(profile: WorkspaceConfig.Tile, target: DesktopInputTarget?, visible: Bool, now: TimeInterval) {
        guard card != nil else { return }
        if self.profile != profile || self.target != target {
            pauseTelemetry()
            self.profile = profile
            self.target = target
        }
        guard visible, target?.id == profile.id, profile.telemetry == true, let ssh = profile.sshTarget else {
            pauseTelemetry()
            return
        }
        guard poll == nil, now >= (nextPoll ?? now) else { return }
        nextPoll = now + 10
        poll = Task { [weak self, operations] in
            do {
                let metrics = try await operations.telemetry(target: ssh)
                guard !Task.isCancelled else { return }
                self?.show(metrics)
            } catch {
                guard !Task.isCancelled else { return }
                self?.card?.showTelemetry("Stats unavailable", detail: error.localizedDescription)
            }
            self?.poll = nil
        }
    }

    func stop() {
        pauseTelemetry()
        card = nil
    }

    private func pauseTelemetry() {
        guard nextPoll != nil else { return }
        poll?.cancel()
        poll = nil
        nextPoll = nil
        card?.showTelemetry(nil, detail: nil)
    }

    private func show(_ metrics: HostTelemetry) {
        let memory = Int((Double(metrics.memoryUsedMiB) * 100 / Double(metrics.memoryTotalMiB)).rounded())
        let cpu = "CPU \(metrics.cpuPercent)%"
        var brief = [cpu, "RAM \(memory)%"]
        var detail = [cpu, "RAM \(metrics.memoryUsedMiB) / \(metrics.memoryTotalMiB) MiB (\(memory)%)"]
        if let load = metrics.gpuPercent {
            brief.append("GPU \(load)%")
            detail.append("GPU \(load)%")
        }
        if let temperature = metrics.gpuTemperatureC { detail.append("GPU temperature \(temperature) °C") }
        if let used = metrics.vramUsedMiB, let total = metrics.vramTotalMiB {
            detail.append("VRAM \(used) / \(total) MiB")
        }
        card?.showTelemetry(brief.joined(separator: " · "), detail: detail.joined(separator: "\n"))
    }
}
#endif
