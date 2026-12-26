import Foundation
import Network

@MainActor
final class WorkspaceNetwork {
    struct Interface: Hashable {
        let type: NWInterface.InterfaceType
        let name: String
        let index: Int
    }

    enum Path: Equatable {
        case offline, unknown, online(Set<Interface>, Set<NWEndpoint>)

        init(status: NWPath.Status, interfaces: [Interface] = [], gateways: [NWEndpoint] = []) {
            switch status {
            case .satisfied: self = .online(Set(interfaces), Set(gateways))
            case .unsatisfied: self = .offline
            case .requiresConnection: self = .unknown
            @unknown default: self = .unknown
            }
        }
    }

    typealias Observe = (@escaping @MainActor @Sendable (Path) -> Void) -> () -> Void
    typealias Schedule = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
    private let observe: Observe
    private let schedule: Schedule
    private var cancelMonitor: (() -> Void)?
    private var cancelDelivery: (() -> Void)?
    private var observation: UUID?
    private var onChange: (@MainActor (Bool) -> Void)?
    private var settled: Path?
    private var pending: (path: Path, id: UUID)?

    init(observe: @escaping Observe, schedule: @escaping Schedule) {
        self.observe = observe
        self.schedule = schedule
    }

    convenience init() {
        self.init(observe: { update in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                let interfaces = path.availableInterfaces
                    .filter { path.usesInterfaceType($0.type) }
                    .map { Interface(type: $0.type, name: $0.name, index: $0.index) }
                MainActor.assumeIsolated {
                    update(Path(status: path.status, interfaces: interfaces, gateways: path.gateways))
                }
            }
            monitor.start(queue: .main)
            return {
                monitor.pathUpdateHandler = nil
                monitor.cancel()
            }
        }, schedule: { delay, action in
            let item = DispatchWorkItem { MainActor.assumeIsolated { action() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        })
    }

    deinit {
        cancelDelivery?()
        cancelMonitor?()
    }

    func start(_ changed: @escaping @MainActor (Bool) -> Void) {
        stop()
        let id = UUID()
        observation = id
        onChange = changed
        cancelMonitor = observe { [weak self] path in
            guard let self, observation == id else { return }
            receive(path)
        }
    }

    func stop() {
        observation = nil
        onChange = nil
        settled = nil
        clearPending()
        cancelMonitor?()
        cancelMonitor = nil
    }

    private func clearPending() {
        pending = nil
        cancelDelivery?()
        cancelDelivery = nil
    }

    private func receive(_ path: Path) {
        guard path != pending?.path else { return }
        clearPending()
        guard path != .unknown, path != settled else { return }
        // Initial connectivity establishes a baseline. Initial loss needs to pause retries.
        if settled == nil, case .online = path {
            settled = path
            return
        }

        let id = UUID()
        pending = (path, id)
        cancelDelivery = schedule(0.5) { [weak self] in
            guard let self, pending?.id == id else { return }
            pending = nil
            cancelDelivery = nil
            settled = path
            onChange?(path != .offline)
        }
    }
}
