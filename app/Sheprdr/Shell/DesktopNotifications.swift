import Foundation
import UserNotifications

@MainActor
protocol DesktopNotificationCenter: AnyObject {
    var delegate: UNUserNotificationCenterDelegate? { get set }
    func requestAlerts(_ reply: @escaping @MainActor (Bool) -> Void)
    func deliver(_ request: UNNotificationRequest)
}

extension UNUserNotificationCenter: DesktopNotificationCenter {
    func requestAlerts(_ reply: @escaping @MainActor (Bool) -> Void) {
        requestAuthorization(options: [.alert]) { granted, _ in
            Task { @MainActor in reply(granted) }
        }
    }

    func deliver(_ request: UNNotificationRequest) {
        add(request, withCompletionHandler: nil)
    }
}

@MainActor
final class DesktopNotifications: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let foregroundOptions: UNNotificationPresentationOptions = [.banner, .list]
    var onOpen: ((String, UInt64) -> Void)?

    private enum Permission { case unknown, requesting, granted }
    private var permission = Permission.unknown
    private let makeCenter: () -> DesktopNotificationCenter?
    private lazy var center = makeCenter()
    private var pending: [String: UNNotificationRequest] = [:]
    // Generations restart from zero when the app relaunches.
    private let launch = UUID().uuidString

    nonisolated static func isPackagedApp(identifier: String?, url: URL) -> Bool {
        identifier == "com.jimdawdy.sheprdr" && url.pathExtension == "app"
    }

    init(center: @escaping () -> DesktopNotificationCenter? = {
        let app = Bundle.main
        guard DesktopNotifications.isPackagedApp(identifier: app.bundleIdentifier, url: app.bundleURL) else { return nil }
        return UNUserNotificationCenter.current()
    }) {
        makeCenter = center
        super.init()
    }

    func requestPermission() {
        guard permission == .unknown, let center else { return }
        permission = .requesting
        center.delegate = self
        center.requestAlerts { [weak self] granted in
            guard let self else { return }
            self.permission = granted ? .granted : .unknown
            if granted {
                for alert in self.pending.values { self.center?.deliver(alert) }
            }
            self.pending.removeAll()
        }
    }

    private func identifier(_ id: String, _ generation: UInt64) -> String {
        "watchdog.\(launch).\(id).\(generation)"
    }

    func post(target: DesktopInputTarget, label: String, mode: DesktopWatchdog.Mode) {
        guard mode != .off, permission != .unknown, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = label
        content.body = mode == .idle ? "The desktop has been idle for 30 seconds." : "The desktop changed."
        content.userInfo = ["tile": target.id, "generation": String(target.generation)]
        let key = identifier(target.id, target.generation)
        let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
        if permission == .requesting { pending[key] = request }
        else { center.deliver(request) }
    }

    func open(_ request: UNNotificationRequest, action: String) {
        let info = request.content.userInfo
        guard action == UNNotificationDefaultActionIdentifier,
              let id = info["tile"] as? String, !id.isEmpty,
              let value = info["generation"] as? String, let generation = UInt64(value),
              request.identifier == identifier(id, generation) else { return }
        onOpen?(id, generation)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                             withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(Self.foregroundOptions)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                             withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request
        let action = response.actionIdentifier
        Task { @MainActor [weak self] in
            self?.open(request, action: action)
            completionHandler()
        }
    }
}
