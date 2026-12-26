import Foundation
import Network
import Testing
@testable import SheprdrCompanion

@MainActor
private final class NetworkHarness {
    typealias Path = WorkspaceNetwork.Path

    let wifi = WorkspaceNetwork.Interface(type: .wifi, name: "en0", index: 4)
    let wired = WorkspaceNetwork.Interface(type: .wiredEthernet, name: "en1", index: 6)
    let vpn = WorkspaceNetwork.Interface(type: .other, name: "utun4", index: 11)
    var observers: [@MainActor (Path) -> Void] = []
    var stops = 0
    var events: [Bool] = []
    var delays: [TimeInterval] = []
    var completions: [@MainActor () -> Void] = []
    var cancellations = Set<Int>()

    lazy var network = WorkspaceNetwork(observe: { [unowned self] update in
        observers.append(update)
        return { [weak self] in self?.stops += 1 }
    }, schedule: { [unowned self] delay, action in
        let id = completions.count
        completions.append(action)
        delays.append(delay)
        return { [weak self] in self?.cancellations.insert(id) }
    })

    func start() { network.start { [weak self] in self?.events.append($0) } }
    func send(_ status: NWPath.Status, _ interfaces: [WorkspaceNetwork.Interface] = [],
              gateways: [NWEndpoint] = []) {
        observers.last?(Path(status: status, interfaces: interfaces, gateways: gateways))
    }
}

@Test @MainActor func workspaceNetworkIgnoresInitialOnlineStatusRepeatedRoutesAndInterfaceOrdering() {
    let test = NetworkHarness()
    test.start()
    test.send(.requiresConnection)
    test.send(.satisfied, [test.wifi, test.vpn])
    test.send(.satisfied, [test.vpn, test.wifi])
    test.send(.satisfied, [test.wifi, test.vpn])
    #expect(test.delays.isEmpty)
    #expect(test.events.isEmpty)
    test.network.stop()
}

@Test @MainActor func workspaceNetworkReportsOfflineAndRecoveryOnceAfterSettling() {
    let test = NetworkHarness()
    test.start()
    test.send(.unsatisfied, [test.wifi])
    test.send(.unsatisfied)
    #expect(test.events.isEmpty)
    #expect(test.delays == [0.5])
    test.completions.last?()
    test.send(.unsatisfied)
    #expect(test.events == [false])
    test.send(.requiresConnection)
    test.send(.satisfied, [test.wifi])
    test.send(.satisfied, [test.wifi])
    #expect(test.delays == [0.5, 0.5])
    #expect(test.events == [false])
    test.completions.last?()
    #expect(test.events == [false, true])
    test.network.stop()
}

@Test @MainActor func workspaceNetworkSuppressesTransientLossAndSupersededRouteChanges() {
    let test = NetworkHarness()
    test.start()
    test.send(.satisfied, [test.wifi])
    test.send(.unsatisfied)
    test.send(.satisfied, [test.wifi])
    test.send(.satisfied, [test.wired])
    test.send(.requiresConnection)
    test.send(.satisfied, [test.wired])
    #expect(test.cancellations == [0, 1])
    for stale in test.completions.dropLast() { stale() }
    #expect(test.events.isEmpty)
    test.completions.last?()
    #expect(test.events == [true])
    test.network.stop()
}

@Test @MainActor func workspaceNetworkDetectsVPNReplacementAndGatewayRoaming() {
    let test = NetworkHarness()
    test.start()
    test.send(.satisfied, [test.wifi])
    test.send(.satisfied, [test.wifi, test.vpn])
    test.completions.last?()
    let replacement = WorkspaceNetwork.Interface(type: .other, name: "utun4", index: 20)
    test.send(.satisfied, [test.wifi, replacement])
    test.completions.last?()
    let first = NWEndpoint.hostPort(host: "192.0.2.1", port: 1)
    let second = NWEndpoint.hostPort(host: "198.51.100.1", port: 1)
    test.send(.satisfied, [test.wifi, replacement], gateways: [first, second])
    test.completions.last?()
    test.send(.satisfied, [replacement, test.wifi], gateways: [second, first])
    test.send(.satisfied, [test.wifi, replacement], gateways: [second])
    test.completions.last?()
    #expect(test.delays.count == 4)
    #expect(test.events == [true, true, true, true])
    test.network.stop()
}

@Test @MainActor func workspaceNetworkStopCancelsOldMonitorsAndPendingDeliveriesAcrossRestarts() {
    let test = NetworkHarness()
    test.start()
    test.send(.satisfied, [test.wifi])
    test.send(.unsatisfied)
    test.start()
    #expect(test.stops == 1)
    #expect(test.cancellations == [0])
    test.send(.satisfied, [test.wired])
    test.send(.unsatisfied)
    test.observers.first?(.init(status: .satisfied, interfaces: [test.wifi]))
    test.completions.first?()
    #expect(test.events.isEmpty)
    #expect(test.delays == [0.5, 0.5])
    test.network.stop()
    test.network.stop()
    test.completions.last?()
    test.send(.unsatisfied)
    #expect(test.events.isEmpty)
    #expect(test.stops == 2)
    #expect(test.cancellations == [0, 1])
    #expect(test.delays.count == 2)
}

@Test @MainActor func workspaceNetworkDefersLossAndRecoveryUntilEachIsStable() {
    let test = NetworkHarness()
    test.start()
    test.send(.satisfied, [test.wifi])
    test.send(.unsatisfied)
    #expect(test.events.isEmpty)
    test.completions.last?()
    #expect(test.events == [false])
    test.send(.satisfied, [test.wifi])
    test.send(.satisfied, [test.wired])
    #expect(test.events == [false])
    #expect(test.cancellations == [1])
    test.completions.last?()
    #expect(test.events == [false, true])
    test.network.stop()
}

@Test @MainActor func workspaceNetworkReleasesPendingWorkAndMonitorOnDeinitialization() {
    var stopped = false, cancelled = false
    var update: (@MainActor (WorkspaceNetwork.Path) -> Void)?
    var network: WorkspaceNetwork? = WorkspaceNetwork(observe: {
        update = $0
        return { stopped = true }
    }, schedule: { _, _ in { cancelled = true } })
    weak var reference = network
    network?.start { _ in }
    update?(.offline)
    network = nil
    #expect(reference == nil)
    #expect(stopped && cancelled)
}

@Test @MainActor func workspaceNetworkStopReleasesCallbackDespiteAlreadyQueuedWork() {
    let test = NetworkHarness()
    weak var reference: NSObject?
    do {
        let owner = NSObject()
        reference = owner
        test.network.start { [owner] _ in _ = owner }
    }
    test.send(.unsatisfied)
    #expect(reference != nil)
    test.network.stop()
    // The fake still retains the old monitor callback and queued delivery.
    #expect(reference == nil)
}
