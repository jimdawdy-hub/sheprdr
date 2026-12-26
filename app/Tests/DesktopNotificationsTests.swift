import Foundation
import Testing
import UserNotifications
@testable import SheprdrCompanion

@MainActor
private final class WatchdogCenter: DesktopNotificationCenter {
    weak var delegate: UNUserNotificationCenterDelegate?
    var requests: [UNNotificationRequest] = []
    var askCount = 0
    var answer: (@MainActor (Bool) -> Void)?

    func requestAlerts(_ reply: @escaping @MainActor (Bool) -> Void) {
        askCount += 1
        answer = reply
    }

    func deliver(_ request: UNNotificationRequest) { requests.append(request) }
}

@Test @MainActor func desktopNotificationsWaitForAnExplicitArmAndPermissionBeforeSendingAlerts() throws {
    let fake = WatchdogCenter()
    var creations = 0
    let notifications = DesktopNotifications {
        creations += 1
        return fake
    }
    let target = DesktopInputTarget(id: "desktop-one", generation: 37, transport: .rdp)
    notifications.post(target: target, label: "Studio", mode: .idle)
    #expect(creations == 0 && fake.askCount == 0 && fake.requests.isEmpty)
    notifications.requestPermission()
    notifications.requestPermission()
    #expect(creations == 1 && fake.askCount == 1)
    #expect(fake.delegate === notifications)
    notifications.post(target: target, label: "Studio", mode: .change)
    #expect(fake.requests.isEmpty)
    fake.answer?(false)
    notifications.post(target: target, label: "Studio", mode: .idle)
    #expect(fake.requests.isEmpty)
    notifications.requestPermission()
    notifications.post(target: target, label: "Studio", mode: .idle)
    fake.answer?(true)
    notifications.post(target: target, label: "Studio", mode: .off)
    try #require(fake.requests.count == 1)
    let alert = fake.requests[0]
    #expect(alert.content.title == "Studio")
    #expect(alert.content.body.contains("30"))
    #expect(alert.trigger == nil)
    #expect(DesktopNotifications.foregroundOptions.contains(.banner))
}

@Test @MainActor func desktopNotificationsOpenOnlyTheirOwnClickedDesktopAndExactGeneration() throws {
    let fake = WatchdogCenter()
    let notifications = DesktopNotifications { fake }
    var opened: [(String, UInt64)] = []
    notifications.onOpen = { opened.append(($0, $1)) }
    notifications.requestPermission()
    fake.answer?(true)
    let target = DesktopInputTarget(id: "vm.7", generation: .max, transport: .moonlight)
    notifications.post(target: target, label: "Design", mode: .change)
    let request = try #require(fake.requests.first)
    #expect(request.content.body.localizedCaseInsensitiveContains("changed"))
    notifications.open(request, action: UNNotificationDismissActionIdentifier)
    let unrelated = UNNotificationRequest(identifier: "other", content: request.content, trigger: nil)
    notifications.open(unrelated, action: UNNotificationDefaultActionIdentifier)
    let malformed = UNNotificationRequest(identifier: request.identifier, content: UNMutableNotificationContent(), trigger: nil)
    notifications.open(malformed, action: UNNotificationDefaultActionIdentifier)
    let other = DesktopNotifications { fake }
    other.onOpen = notifications.onOpen
    other.open(request, action: UNNotificationDefaultActionIdentifier)
    #expect(opened.isEmpty)
    notifications.open(request, action: UNNotificationDefaultActionIdentifier)
    #expect(opened.count == 1)
    #expect(opened.first?.0 == target.id && opened.first?.1 == target.generation)
}

@Test @MainActor func desktopNotificationsRequireThePackagedAppBeforeUsingTheSystemCenter() {
    let app = URL(fileURLWithPath: "/Applications/Sheprdr.app")
    let tool = URL(fileURLWithPath: "/tmp/SheprdrCompanion")
    #expect(!DesktopNotifications.isPackagedApp(identifier: nil, url: app))
    #expect(!DesktopNotifications.isPackagedApp(identifier: "org.example.test", url: app))
    #expect(!DesktopNotifications.isPackagedApp(identifier: "com.jimdawdy.sheprdr", url: tool))
    #expect(DesktopNotifications.isPackagedApp(identifier: "com.jimdawdy.sheprdr", url: app))
}
